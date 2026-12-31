"""Does the finished model answer differently from its base? Exit 0 if so.

    python3 prove.py <model> [<base>] [<url>]

A server can load an adapter without an error and not apply it: a renamed layer
is enough. So this compares how likely both find the same text, token by token,
with the base against itself as the measure of noise. It says that the adapter
is in use, not that it is any good. `probe.txt` beside this file replaces the
text, a line each; lines like the training data show the difference best.
"""

import json
import os
import sys
import time
import urllib.error
import urllib.request

LINES = [
    "The quick brown fox jumps over the lazy dog, and the dog looks up.",
    "Summary of the meeting: three people agreed to move the date to Friday.",
    '{"title": "An example", "items": [1, 2, 3], "done": false}',
    "Question: What is the capital of France?\nAnswer: The capital of France is Paris.",
]
FLOOR = 0.05  # well over what batching alone moves a log-probability by


def ask(url, model, text):
    body = {"model": model, "prompt": text, "max_tokens": 1, "temperature": 0, "echo": True, "logprobs": 0}
    request = urllib.request.Request(url + "/v1/completions", json.dumps(body).encode(), {"Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=120) as answer:
        got = json.load(answer)["choices"][0]["logprobs"]["token_logprobs"]
    # The first token has none, and the last was made up by each model.
    return [x for x in got[:-1] if x is not None]


def furthest(a, b):
    if len(a) != len(b) or not a:
        raise SystemExit("prove: the two answers do not cover the same text")
    return max(abs(x - y) for x, y in zip(a, b))


def wait_until_up(url, limit=1200):
    end = time.monotonic() + limit
    while True:
        try:
            return urllib.request.urlopen(url + "/v1/models", timeout=5).close()
        except (urllib.error.URLError, OSError):
            if time.monotonic() > end:
                raise SystemExit("prove: the server never answered") from None
            time.sleep(1)


def main(model, base="base", url="http://127.0.0.1:8000"):
    own = os.path.join(os.path.dirname(os.path.abspath(__file__)), "probe.txt")
    lines = LINES
    if os.path.exists(own):
        with open(own) as f:
            lines = [line.rstrip("\n") for line in f if line.strip()]
    wait_until_up(url)
    noise = change = 0.0
    for line in lines:
        first = ask(url, base, line)
        noise = max(noise, furthest(first, ask(url, base, line)))
        change = max(change, furthest(first, ask(url, model, line)))
    applied = change > max(FLOOR, 5 * noise)
    print(
        f"{model} {'is in use' if applied else 'CHANGES NOTHING'}: "
        f"up to {change:.3f} from its base, which is up to {noise:.3f} from itself",
        flush=True,
    )
    if not applied:
        print("Often the adapter's layer names are not the server's: see its first keys, and how the base was loaded.", flush=True)
    return 0 if applied else 1


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
