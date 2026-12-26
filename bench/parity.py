"""Compare fresh, uninstrumented servers on the same three prompts."""
import argparse
import csv
import os
from ablate import OUT, measure

parser = argparse.ArgumentParser()
parser.add_argument('route', choices=['q4', 'iq4', 'rows16', 'tree', 'q4-bfs', 'iq4-bfs'])
parser.add_argument('--cvec', action='store_true')
parser.add_argument('--check', action='store_true')
parser.add_argument('--tag', default='')
args = parser.parse_args()
iq = args.route not in ('q4', 'q4-bfs')
q = 'IQ4_XS' if iq else 'Q4_K_XL'
route = 'normal'
os.environ['CITRI_TREE'] = '1' if args.route.endswith('-bfs') else '0'
os.environ['CITRI_IQ4_TREE'] = '1' if args.route == 'tree' else '0'
OUT.mkdir(parents=True, exist_ok=True)
name = 'parity-' + args.route + ('-cvec' if args.cvec else '') + args.tag
rows = measure(q, route, rows16=iq and args.route != 'iq4', cvec=args.cvec, check=args.check)
(OUT / f'{q}-{route}.log').rename(OUT / f'{name}.log')
with (OUT / f'{name}.csv').open('w') as f:
    writer = csv.writer(f, lineterminator='\n')
    writer.writerow('quant route cvec task prompt_n prompt_ms decode_ms message_sha256 rounds accepted proposed draft_ms_per_round verify_ms_per_round'.split())
    for row in rows:
        writer.writerow([q, args.route, int(args.cvec), *row[2:]])
print(name, round(255000 * len(rows) / sum(r[5] for r in rows), 2), 'tok/s', flush=True)
