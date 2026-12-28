"""JSON-lines adapter for Shreyansh Jain's local Movie Companion engine."""
import json
import os
import subprocess
import sys
import traceback

from companion import Companion
from providers import APIConversation


def send(kind, value):
    print(json.dumps({kind: value}, ensure_ascii=False), flush=True)


class EmbeddedPlayer:
    """Supply the native player's state and send back AI playback commands."""
    def __init__(self):
        self.path = None
        self.position = 0.0
        self.state = "paused"

    def status(self):
        return {"path": self.path, "position": self.position, "state": self.state}

    def command(self, name):
        if name == "pl_forcepause":
            self.state = "paused"
            send("action", {"type": "pause"})
        elif name == "pl_forceresume":
            self.state = "playing"
            send("action", {"type": "play"})
        elif name.startswith("seek&val="):
            send("action", {"type": "seek", "seconds": float(name.split("=", 1)[1])})


def main():
    player = EmbeddedPlayer()
    engine = None
    try:
        for line in sys.stdin:
            try:
                request = json.loads(line)
                kind = request["type"]
                if kind == "load":
                    if engine and engine.claude:
                        engine.claude.close()
                    config = request.get("config") or {"provider": "claude_cli", "model": os.environ.get("CINEMATE_MODEL", "claude-opus-5-6"), "vision": True}
                    provider = config["provider"]
                    model = config["model"]
                    if provider == "claude_cli":
                        engine = Companion(player, model, vision=config.get("vision", True), memory=request.get("memory", ""))
                    else:
                        engine = Companion(player, model, session_factory=lambda _: APIConversation(config), vision=config.get("vision", True), memory=request.get("memory", ""))
                    player.path = request["path"]
                    player.position = 0.0
                    player.state = "paused"
                    _, video, _ = engine.now()
                    send("loaded", {"duration": video.duration, "subtitles": bool(video.lines)})
                    if provider == "claude_cli":
                        try:
                            auth = subprocess.run(["claude", "auth", "status"], capture_output=True, text=True, timeout=10)
                            send("auth", bool(json.loads(auth.stdout).get("loggedIn")) or bool(os.environ.get("ANTHROPIC_API_KEY")))
                        except (OSError, ValueError, subprocess.TimeoutExpired):
                            send("auth", False)
                    else:
                        requires_key = provider in {"openai", "gemini", "anthropic"}
                        send("auth", bool(model and config.get("endpoint") and (config.get("apiKey") or not requires_key)))
                elif kind == "ask":
                    if engine is None:
                        raise RuntimeError("Open a movie first.")
                    player.position = float(request["position"])
                    player.state = request.get("state", "paused")
                    for event, value in engine.ask(request["question"]):
                        send(event, value)
                    send("done", True)
                elif kind == "quit":
                    break
            except Exception as error:
                send("error", str(error))
                traceback.print_exc(file=sys.stderr)
                send("done", True)
    finally:
        if engine and engine.claude:
            engine.claude.close()


if __name__ == "__main__":
    main()
