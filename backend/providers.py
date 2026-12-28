"""Provider adapters for the original Companion conversation protocol."""
import json
import urllib.error
import urllib.parse
import urllib.request

from companion import ANSWER_TIMEOUT, SYSTEM_PROMPT

API_PROMPT = SYSTEM_PROMPT + (
    "\nThis connection has no web search tool. Do not claim that you searched online. "
    "Use the supplied movie context and your knowledge; qualify uncertain trivia. "
    "If no images are provided, rely on subtitles and timing and explain visual uncertainty."
)


def endpoint(base, suffix):
    url = base.rstrip("/")
    return url if url.endswith(suffix) else url + suffix


class NoRedirect(urllib.request.HTTPRedirectHandler):
    """Avoid forwarding API credentials to a redirected host."""
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class APIConversation:
    def __init__(self, config):
        self.config = config
        self.provider = config["provider"]
        self.model = config["model"]
        self.history = []
        self.failed = False
        self.opener = urllib.request.build_opener(NoRedirect())

    def alive(self):
        return not self.failed

    def close(self):
        self.history.clear()

    def _content(self, parts, kind):
        converted = []
        for part in parts:
            if part["type"] == "text":
                converted.append({"text": part["text"]} if kind == "gemini" else part)
            elif self.config.get("vision", True) and part["type"] == "image":
                source = part["source"]
                if kind == "gemini":
                    converted.append({"inlineData": {"mimeType": source["media_type"], "data": source["data"]}})
                elif kind == "anthropic":
                    converted.append(part)
                else:
                    converted.append({"type": "image_url", "image_url": {"url": f"data:{source['media_type']};base64,{source['data']}"}})
        return converted

    def _request(self, turns):
        config = self.config
        base = config["endpoint"]
        key = config.get("apiKey", "")
        headers = {"Content-Type": "application/json", "Accept": "text/event-stream, application/json"}
        if self.provider == "gemini":
            url = endpoint(base, "/models/" + urllib.parse.quote(self.model.removeprefix("models/"), safe="") + ":streamGenerateContent") + "?alt=sse"
            headers["x-goog-api-key"] = key
            body = {
                "systemInstruction": {"parts": [{"text": API_PROMPT}]},
                "contents": [
                    {"role": "model" if role == "assistant" else "user", "parts": self._content(parts, "gemini")}
                    for role, parts in turns
                ],
            }
        elif self.provider == "anthropic":
            url = endpoint(base, "/messages")
            headers.update({"x-api-key": key, "anthropic-version": "2023-06-01"})
            body = {
                "model": self.model, "max_tokens": 1200, "system": API_PROMPT, "stream": True,
                "messages": [{"role": role, "content": self._content(parts, "anthropic")} for role, parts in turns],
            }
        else:
            url = endpoint(base, "/chat/completions")
            if key:
                headers["Authorization"] = "Bearer " + key
            body = {
                "model": self.model, "stream": True,
                "messages": [{"role": "system", "content": API_PROMPT}] + [
                    {"role": role, "content": self._content(parts, "openai")} for role, parts in turns
                ],
            }
        req = urllib.request.Request(url, data=json.dumps(body).encode(), headers=headers, method="POST")
        with self.opener.open(req, timeout=ANSWER_TIMEOUT) as response:
            content_type = response.headers.get("Content-Type", "")
            if "text/event-stream" not in content_type:
                yield self._answer(json.load(response))
                return
            for line in response:
                if not line.startswith(b"data:"):
                    continue
                data = line[5:].strip()
                if data == b"[DONE]":
                    break
                if data:
                    yield self._delta(json.loads(data))

    def _delta(self, data):
        if data.get("error") or data.get("type") == "error":
            raise ValueError("Provider stream error")
        if self.provider == "anthropic":
            if data.get("type") == "content_block_delta":
                return data.get("delta", {}).get("text", "")
            return ""
        if self.provider == "gemini":
            return "".join(
                part.get("text", "")
                for candidate in data.get("candidates", [])
                for part in candidate.get("content", {}).get("parts", [])
                if not part.get("thought")
            )
        choices = data.get("choices") or []
        if not choices:
            return ""
        return choices[0].get("delta", {}).get("content") or ""

    def _answer(self, data):
        if self.provider == "gemini":
            return "".join(part.get("text", "") for part in data["candidates"][0]["content"]["parts"] if not part.get("thought"))
        if self.provider == "anthropic":
            return "".join(part.get("text", "") for part in data["content"] if part.get("type") == "text")
        message = data["choices"][0]["message"]["content"]
        if isinstance(message, str):
            return message
        if isinstance(message, list):
            return "".join(part.get("text", "") for part in message if isinstance(part, dict))
        return ""

    def ask(self, content):
        # Preserve conversation context and the original automatic action markers.
        # Commit only successful turns so failed requests can be retried safely.
        turns = self.history + [("user", content)]
        yield "status", f"Thinking with {self.model}…"
        try:
            pieces = []
            for delta in self._request(turns):
                if delta:
                    pieces.append(delta)
                    yield "text", delta
            answer = "".join(pieces).strip()
            if not answer:
                self.failed = not self.history
                yield "error", "The model returned no answer. Try another model or question."
                return
            self.history = turns + [("assistant", [{"type": "text", "text": answer}])]
        except urllib.error.HTTPError as error:
            self.failed = not self.history
            # Some server error bodies echo credentials or submitted video content.
            yield "error", f"AI provider returned HTTP {error.code}. Check the model name, API key, endpoint, and vision support."
        except (urllib.error.URLError, TimeoutError, OSError):
            self.failed = not self.history
            yield "error", "Could not reach the AI provider. Check its endpoint and network connection."
        except (ValueError, KeyError, IndexError, TypeError):
            self.failed = not self.history
            yield "error", "The provider returned an unexpected response. Check model compatibility."
