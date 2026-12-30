"""Loopback-only test harness. Never records payloads or serves real summaries."""
import argparse
import collections
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
import subprocess
import threading


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def send(self, code, payload):
        raw = json.dumps(payload, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        if self.path == "/v1/auth/models":
            header = self.headers.get("Authorization")
            if header != "Bearer fixture-right":
                self.server.seen["no-key" if header is None else "bad-key"] += 1
                return self.send(401, {"error": "must-not-echo-server-body"})
            self.server.seen["authorized"] += 1
            return self.send(200, {"data": [{"id": "test-auth", "max_model_len": 8192}]})
        if self.path != "/v1/models":
            return self.send(404, {})
        if "Authorization" in self.headers:
            return self.send(401, {})
        self.send(200, {"data": [{"id": "tape-fixture", "max_model_len": 16384}]})

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        if length > 2**20:
            return self.send(413, {})
        try:
            request = json.loads(self.rfile.read(length))
            model = request["model"]
            system, user = request["messages"]
            assert system["role"] == "system" and user["role"] == "user"
            text, prompt = user["content"], system["content"]
            if self.path == "/v1/tokenize":
                if model == "deny":
                    return self.send(401, {})
                if model == "counted":
                    return self.send(200, {"count": 1025, "max_model_len": 1536})
                if model == "tokenize":
                    return self.send(200, {"count": 1300, "max_model_len": 8192})
                return self.send(404, {})
            if self.path == "/v1/auth/chat/completions":
                if self.headers.get("Authorization") != "Bearer fixture-right":
                    return self.send(401, {})
                assert text == "Test" and model == "test-auth"
                return self.send(200, {"choices": [{"message": {"content": "OK"}}]})
            if self.path != "/v1/chat/completions":
                return self.send(404, {})
            if self.server.scenario and model == "short-probe" and text == "Test":
                return self.send(200, {"choices": [{"message": {"content": ""}, "finish_reason": "length"}]})
            if self.server.scenario and model in ("thinker", "endless"):
                plain = request.get("chat_template_kwargs") == {"enable_thinking": False}
                self.server.seen[model] += 1
                done = plain and model == "thinker"
                return self.send(200, {"choices": [{"message": {"content": "short" if done else ""}, "finish_reason": "stop" if done else "length"}]})
            if self.server.scenario:
                out = self.check(model, prompt, text, request["max_tokens"])
                if out is None:
                    return self.send(400, {"error": {"code": "context_length_exceeded"}})
            else:
                out = "# Синтетическая проверка Tape\n\nТестовый ответ локальной заглушки."
            self.send(200, {"choices": [{"message": {"content": out}, "finish_reason": "stop"}]})
        except (ValueError, KeyError, TypeError, AssertionError):
            self.send(400, {"error": {"code": "unexpected_request"}})

    def check(self, model, prompt, text, reserve):
        if text == "Test":
            assert self.headers.get("Authorization") == "Bearer fixture-right"
            return "OK"
        assert not self.headers.get("Authorization")
        assert "Сформируй итоги." in prompt
        self.server.seen[model] += 1
        if model in ("tape-fixture", "retry"):
            assert text == '[00:15] Speaker 1 — A "test" at C:\\demo\n[00:30] Я — новая строка\n'
            assert reserve > 10000
            return "# Готово"
        if model in ("tokenize", "estimated"):
            assert text.count("планирования.") == 90 and reserve == 512
            return "whole"
        if "Объедини частичные итоги" in prompt:
            assert text.count("заметка") >= 2
            return "merged"
        if "Это фрагмент" in prompt:
            assert "[00:15]" in text
            return "[00:15] заметка"
        assert model == "overflow" and text.count("планирования.") == 90
        return None


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--serve", action="store_true", help="Manual synthetic smoke-test mode")
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with HTTPServer(("127.0.0.1", args.port), Fixture) as server:
        server.scenario = not args.serve
        server.seen = collections.Counter()
        port = server.server_port
        if args.serve:
            print(f"http://127.0.0.1:{port}/v1  model=tape-fixture", flush=True)
            server.serve_forever()
            return
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            subprocess.run(
                ["blood", "test", "--engine", "native", "-k", "loopback OpenAI fixture"],
                env=dict(os.environ, TAPE_LLM_TEST_PORT=str(port)),
                check=True,
            )
            assert server.seen["tape-fixture"] == 1
            assert server.seen["no-key"] == 1
            assert server.seen["bad-key"] == 1
            assert server.seen["authorized"] == 1
            assert server.seen["retry"] == 1
            assert server.seen["tokenize"] == 1
            assert server.seen["deny"] == 0
            assert server.seen["overflow"] >= 4
            assert server.seen["estimated"] == 1
            assert server.seen["counted"] >= 3
            assert server.seen["thinker"] == 2 and server.seen["endless"] == 2
            print("Checked completion counts:", dict(server.seen))
        finally:
            server.shutdown()
            worker.join()


if __name__ == "__main__":
    main()
