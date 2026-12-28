"""Send a local PNG or JPEG to the Citri vision endpoint."""

import argparse
import base64
import json
import os
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.request import ProxyHandler, Request, build_opener


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("image", type=Path)
    parser.add_argument("prompt", nargs="?", default="この画像の内容を日本語で説明してください。")
    parser.add_argument("--port", type=int, default=os.environ.get("PORT", "18653"))
    args = parser.parse_args()
    if not 1 <= args.port <= 65535:
        parser.error("port must be between 1 and 65535")

    try:
        image = args.image.read_bytes()
    except OSError as exc:
        parser.exit(1, f"Cannot read image: {exc}\n")
    if image.startswith(b"\x89PNG\r\n\x1a\n"):
        mime = "image/png"
    elif image.startswith(b"\xff\xd8\xff"):
        mime = "image/jpeg"
    else:
        parser.error("image must be a PNG or JPEG")

    encoded = base64.b64encode(image).decode("ascii")
    payload = {
        "model": "muse-glimmer-1.5-30b",
        "temperature": 0,
        "max_tokens": 512,
        "messages": [{"role": "user", "content": [
            {"type": "text", "text": args.prompt},
            {"type": "image_url", "image_url": {"url": f"data:{mime};base64,{encoded}"}},
        ]}],
    }
    request = Request(
        f"http://127.0.0.1:{args.port}/v1/chat/completions",
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json"},
    )
    try:
        with build_opener(ProxyHandler({})).open(request, timeout=300) as response:
            result = json.load(response)
        answer = result["choices"][0]["message"]["content"]
        if not isinstance(answer, str) or not answer.strip():
            parser.exit(1, "Server returned an empty answer\n")
    except HTTPError as exc:
        detail = exc.read(4096).decode("utf-8", errors="replace")
        parser.exit(1, f"Server returned HTTP {exc.code}: {detail}\n")
    except (URLError, OSError) as exc:
        parser.exit(1, f"Request failed: {exc}\n")
    except (ValueError, TypeError, KeyError, IndexError) as exc:
        parser.exit(1, f"Unexpected server response: {exc}\n")
    print(answer)


if __name__ == "__main__":
    main()
