"""Measure adaptive routes on a single GPU, with no control vector."""
import csv
import hashlib
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import time
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'work' / 'ablation'
PORT = 18793
BASE = f'http://127.0.0.1:{PORT}/v1/'
PROMPTS = [
    'Say hello',
    'Implement a small Python LRU cache with a complete unittest suite and explain the complexity.',
    '分散データベースで一貫性と可用性を両立するための設計について、具体例を3つ挙げて詳しく解説してください。',
    'Write a detailed guide to growing tomatoes in containers, covering all seasons and common problems.',
]
STATS = re.compile(r'bench-decode-stats: (\d+) rounds, 256 emitted, (\d+)/(\d+) accepted, draft ([\d.]+) ms/round, verify ([\d.]+) ms/round')


def measure(quant, route, *, trace_dir=None, cvec=False, rows16=False, check=False):
    env = dict(os.environ, BENCH_ROUTE=route,
               CITRI_IQ4_ROWS16='1' if rows16 else '0',
               RUBYOPT='-r./bench/routes', CITRI_CVEC='')
    cmd = ['./serve.sh', '--quant', quant, '--mode', 'adaptive', '--vision', 'off',
           '--context-size', '131072', '--port', str(PORT)]
    if cvec:
        cmd.extend(['--cvec-mode', 'project'])
    OUT.mkdir(parents=True, exist_ok=True)
    log = OUT / f'{quant}-{route}.log'
    if trace_dir:
        log = trace_dir / f'{quant}.log'
        enable = trace_dir / f'{quant}.enabled'
        enable.unlink(missing_ok=True)
        env.update(CITRI_PROFILE_EXTRAS='1', RUBYOPT='-r./bench/verify_gpu',
                   TRACE_ENABLE=str(enable), TRACE_FILE=str(trace_dir / f'{quant}.jsonl'))
    results = []
    with log.open('w') as stream:
        server = subprocess.Popen(cmd, cwd=ROOT, env=env, stdout=stream, stderr=stream)
        try:
            for _ in range(180):
                if server.poll() is not None:
                    raise RuntimeError(log.read_text()[-1500:])
                try:
                    with urlopen(BASE + 'models', timeout=2):
                        break
                except OSError:
                    time.sleep(1)
            else:
                raise TimeoutError(log)
            for i, prompt in enumerate(PROMPTS):
                data = dict(model='muse-glimmer-1.5-30b', temperature=0, cache_prompt=False, reasoning_effort='low',
                            max_tokens=256 if i else 64, messages=[dict(role='user', content=prompt)])
                req = Request(BASE + 'chat/completions', json.dumps(data).encode(),
                              {'Content-Type': 'application/json'})
                with urlopen(req, timeout=300) as response:
                    reply = json.load(response)
                if check:
                    msg = reply['choices'][0]['message']
                    print(i, repr((msg.get('content') or '')[:100]), flush=True)
                if not i:
                    if trace_dir:
                        enable.touch()
                    continue
                t = reply['timings']
                if t['predicted_n'] != 256 or t['cache_n']:
                    raise ValueError(t)
                message = json.dumps(reply['choices'][0]['message'], sort_keys=True)
                results.append([quant, route, i, t['prompt_n'], round(t['prompt_ms'], 3),
                                round(t['predicted_ms'], 3), hashlib.sha256(message.encode()).hexdigest()])
            if check:
                for script in ('tools/smoke.py', 'tools/bench-agent.py'):
                    subprocess.run(['python3', script], cwd=ROOT, env=dict(env, PORT=str(PORT)), check=True)
        finally:
            if server.poll() is None:
                server.terminate()
            try:
                server.wait(15)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait()
    return [row + list(stats) for row, stats in zip(results, STATS.findall(log.read_text())[:len(results)], strict=True)]


if __name__ == '__main__':
    OUT.mkdir(parents=True, exist_ok=True)
    with socket.socket() as probe:
        probe.bind(('127.0.0.1', PORT))
    subprocess.run(['bash', 'bench/stride.sh'], cwd=ROOT, check=True)
    with (OUT / 'results.csv').open('w') as f:
        writer = csv.writer(f, lineterminator='\n')
        writer.writerow('quant route task prompt_n prompt_ms decode_ms message_sha256 rounds accepted proposed draft_ms_per_round verify_ms_per_round'.split())
        for q, routes in [('IQ4_XS', ['normal', 'stride']), ('Q4_K_XL', ['normal'])]:
            for route in routes:
                rows = measure(q, route)
                writer.writerows(rows)
                f.flush()
                print(q, route, round(765000 / sum(r[5] for r in rows), 2), 'tok/s', flush=True)
