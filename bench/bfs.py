"""Compare warmed local servers on identical uncached requests."""
import csv
import hashlib
import json
import sys
from urllib.request import Request, urlopen
from ablate import PROMPTS

tasks = [
    ('fib', 'Write a Python function that returns the nth Fibonacci number iteratively. Include a short explanation.', 200),
    ('sort', 'Write a Python implementation of merge sort with a brief explanation and one example.', 200),
    *[(name, text, 256) for name, text in zip(['cache', 'database', 'tomato'], PROMPTS[1:], strict=True)],
]
with open(sys.argv[1], 'w') as f:
    writer = csv.writer(f, lineterminator='\n')
    writer.writerow('task prompt_n prompt_ms predicted_n predicted_ms message_sha256'.split())
    for name, text, limit in tasks:
        data = dict(model='muse-glimmer-1.5-30b', temperature=0, cache_prompt=False, reasoning_effort='low', max_tokens=limit,
                    messages=[dict(role='user', content=text)])
        req = Request('http://127.0.0.1:18653/v1/chat/completions', json.dumps(data).encode(),
                      {'Content-Type': 'application/json'})
        with urlopen(req, timeout=300) as response:
            result = json.load(response)
        t = result['timings']
        if t['cache_n']:
            raise ValueError(t)
        msg = json.dumps(result['choices'][0]['message'], sort_keys=True)
        writer.writerow([name, t['prompt_n'], round(t['prompt_ms'], 3), t['predicted_n'],
                         round(t['predicted_ms'], 3), hashlib.sha256(msg.encode()).hexdigest()])
        print(name, t['predicted_n'], round(t['predicted_per_second'], 2), flush=True)
