"""prove.py against a small stand-in server: applied, ignored, and merely noisy."""

import http.server
import json
import threading

import prove


def serve(moved, noise):
    asked = []

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            self.answer({"data": []})

        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            asked.append(body["model"])
            shift = (moved if body["model"] == "mine" else 0) + noise * (len(asked) % 3)
            self.answer({"choices": [{"logprobs": {"token_logprobs": [None, -1.0, -2.0 - shift, -9.0 * len(asked)]}}]})

        def answer(self, value):
            data = json.dumps(value).encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return f"http://127.0.0.1:{server.server_port}"


assert prove.main("mine", "base", serve(0.8, 0.0)) == 0, "a change was not seen"
assert prove.main("mine", "base", serve(0.0, 0.0)) == 1, "an ignored adapter passed"
assert prove.main("mine", "base", serve(0.0, 0.3)) == 1, "noise passed for a change"
assert prove.main("mine", "base", serve(0.02, 0.0)) == 1, "less than batching moves it passed"
print("ok")
