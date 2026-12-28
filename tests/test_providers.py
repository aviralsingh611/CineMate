"""Local HTTP fixtures for streamed multimodal replies and marker parsing."""
import json
import sys
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))
from companion import split_markers
from providers import APIConversation


class ProviderHandler(BaseHTTPRequestHandler):
    requests = []

    def log_message(self, *_args):
        pass

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.requests.append((self.path, body))
        pieces = ["Look at the scene. ", "Go here. [[ju", "mp 0:00:03]]"]
        if self.path.endswith("/messages"):
            events = [{"type": "content_block_delta", "delta": {"type": "text_delta", "text": text}} for text in pieces]
        elif ":streamGenerateContent" in self.path:
            events = [{"candidates": [{"content": {"parts": [{"text": text}]}}]} for text in pieces]
        elif body["model"] == "json-model":
            result = {"choices": [{"message": {"content": "JSON fallback"}}]}
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(json.dumps(result).encode())
            return
        else:
            events = [{"choices": [{"delta": {"content": text}}]} for text in pieces]
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        for event in events:
            self.wfile.write(b"data: " + json.dumps(event).encode() + b"\n\n")
            self.wfile.flush()


class ProviderTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = ThreadingHTTPServer(("127.0.0.1", 0), ProviderHandler)
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join()

    def config(self, provider, model="test-model", vision=True):
        return {
            "provider": provider, "model": model, "vision": vision,
            "endpoint": f"http://127.0.0.1:{self.server.server_port}/v1",
            "apiKey": "mock-key",
        }

    def test_streams_and_markers(self):
        content = [
            {"type": "text", "text": "Question"},
            {"type": "image", "source": {"media_type": "image/jpeg", "data": "YWJj"}},
        ]
        for provider in ["openai", "anthropic", "gemini", "ollama", "compatible"]:
            with self.subTest(provider=provider):
                session = APIConversation(self.config(provider))
                events = list(split_markers(session.ask(content)))
                self.assertIn(("jump", 3), events)
                self.assertEqual("".join(value for kind, value in events if kind == "text"), "Look at the scene. Go here. ")
                self.assertEqual(len(session.history), 2)
                list(session.ask([{"type": "text", "text": "Follow-up"}]))
                self.assertEqual(len(session.history), 4)
                path, body = ProviderHandler.requests[-1]
                self.assertIn("YWJj", json.dumps(body))
                if provider == "gemini":
                    self.assertIn(":streamGenerateContent", path)
                else:
                    self.assertTrue(body["stream"])

    def test_json_fallback_and_text_only(self):
        session = APIConversation(self.config("compatible", model="json-model", vision=False))
        events = list(session.ask([
            {"type": "text", "text": "Question"},
            {"type": "image", "source": {"media_type": "image/jpeg", "data": "YWJj"}},
        ]))
        self.assertIn(("text", "JSON fallback"), events)
        self.assertNotIn("YWJj", json.dumps(ProviderHandler.requests[-1][1]))


if __name__ == "__main__":
    unittest.main()
