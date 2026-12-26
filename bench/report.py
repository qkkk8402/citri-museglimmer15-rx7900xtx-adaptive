"""Summarize bench/ablate.py CSV, weighting per-round means by round count."""
import csv
import sys
from pathlib import Path

source = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[1] / 'work/ablation/results.csv'
groups = {}
with source.open() as f:
    for row in csv.DictReader(f):
        groups.setdefault((row['quant'], row['route']), []).append(row)

print('quant route prefill_tok/s decode_tok/s draft_ms/round verify_ms/round tokens/round matches')
for (quant, route), rows in groups.items():
    reference = groups[quant, 'normal']
    if [r['task'] for r in rows] != ['1', '2', '3']:
        raise ValueError((quant, route))
    matches = sum(a['message_sha256'] == b['message_sha256'] for a, b in zip(rows, reference, strict=True))
    rounds = sum(int(r['rounds']) for r in rows)
    prefill = 1000 * sum(int(r['prompt_n']) for r in rows) / sum(float(r['prompt_ms']) for r in rows)
    decode = 765000 / sum(float(r['decode_ms']) for r in rows)
    means = [sum(int(r['rounds']) * float(r[key]) for r in rows) / rounds
             for key in ('draft_ms_per_round', 'verify_ms_per_round')]
    print(quant, route, *(f'{v:.2f}' for v in (prefill, decode, *means, 768 / rounds)), f'{matches}/3')
