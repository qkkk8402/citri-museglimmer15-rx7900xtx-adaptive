"""Check an already running server using the Python standard library."""
import json
import os
from urllib.request import Request, urlopen

url = "http://127.0.0.1:%d/v1/chat/completions" % int(os.environ.get("PORT", "18653"))
data = {
    "model": "muse-glimmer-1.5-30b",
    "temperature": 0,
    "reasoning_effort": "low",
    "max_tokens": 256,
    "messages": [{"role": "user", "content": "What is 17 + 25? Reply with just the number."}],
}
request = Request(url, json.dumps(data).encode(), {"Content-Type": "application/json"})
with urlopen(request, timeout=120) as response:
    result = json.load(response)
answer = result["choices"][0]["message"].get("content") or ""
if "42" not in answer:
    raise SystemExit(f"Unexpected response: {answer!r}")
print(answer.strip(), result["usage"])
