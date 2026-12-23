"""Check an already running Citri server with a short text request."""

import argparse
import json
import os
from urllib.error import HTTPError, URLError
from urllib.request import ProxyHandler, Request, build_opener


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=os.environ.get("PORT", "18653"),
                        help="loopback port (defaults to PORT or 18653)")
    parser.add_argument("--timeout", type=float, default=120, metavar="SECONDS",
                        help="request timeout (default: 120 seconds)")
    args = parser.parse_args()
    if not 1 <= args.port <= 65535:
        parser.error("port must be between 1 and 65535")
    if not 0 < args.timeout < float("inf"):
        parser.error("timeout must be positive and finite")

    data = {
        "model": "muse-glimmer-1.5-30b",
        "temperature": 0,
        "reasoning_effort": "low",
        "max_tokens": 256,
        "messages": [{"role": "user", "content": "What is 17 + 25? Reply with just the number."}],
    }
    request = Request(
        f"http://127.0.0.1:{args.port}/v1/chat/completions",
        json.dumps(data).encode("utf-8"),
        {"Content-Type": "application/json"},
    )
    try:
        with build_opener(ProxyHandler({})).open(request, timeout=args.timeout) as response:
            result = json.load(response)
        answer = result["choices"][0]["message"].get("content") or ""
        usage = result["usage"]
    except HTTPError as exc:
        detail = exc.read(4096).decode("utf-8", errors="replace")
        parser.exit(1, f"Server returned HTTP {exc.code}: {detail}\n")
    except (URLError, OSError, OverflowError) as exc:
        parser.exit(1, f"Request failed: {exc}\n")
    except (ValueError, TypeError, AttributeError, KeyError, IndexError) as exc:
        parser.exit(1, f"Unexpected server response: {exc}\n")

    if not isinstance(answer, str) or "42" not in answer:
        parser.exit(1, f"Unexpected response: {answer!r}\n")
    print(answer.strip(), usage)


if __name__ == "__main__":
    main()
