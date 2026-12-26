"""Time uncached short prompts and 2K prompt processing on a warm server."""
import csv
import json
import sys
from urllib.request import Request, urlopen

with open(sys.argv[1], 'w') as f:
    writer = csv.writer(f, lineterminator='\n')
    writer.writerow(['repeat', 'words', 'prompt_n', 'prompt_ms', 'response'])
    for trial in range(3):
        for size in ([1] if not trial else []) + [14, 130, 305, 1910]:
            prompt = f'{trial}/{size}: Count these words. ' + ' raspberry' * size
            body = dict(model='muse-glimmer-1.5-30b', temperature=0, cache_prompt=False, max_tokens=3,
                        reasoning_effort='low', messages=[dict(role='user', content=prompt)])
            req = Request('http://127.0.0.1:18653/v1/chat/completions', json.dumps(body).encode(),
                          {'Content-Type': 'application/json'})
            with urlopen(req, timeout=300) as response:
                data = json.load(response)
            t = data['timings']
            if t['cache_n']:
                raise ValueError(t)
            if size != 1:
                writer.writerow([trial, size, t['prompt_n'], t['prompt_ms'], json.dumps(data['choices'][0]['message'])])
                print(size, t['prompt_n'], round(t['prompt_ms'], 2), flush=True)
