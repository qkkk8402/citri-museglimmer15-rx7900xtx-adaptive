"""Compare the mixed-scale 16-token kernel with the current IQ4 default."""
import argparse
import csv
from ablate import OUT, measure

parser = argparse.ArgumentParser()
parser.add_argument('--cvec', action='store_true')
args = parser.parse_args()
name = 'rows16-cvec' if args.cvec else 'rows16'
OUT.mkdir(parents=True, exist_ok=True)
with (OUT / f'{name}.csv').open('w') as f:
    writer = csv.writer(f, lineterminator='\n')
    writer.writerow('trial quant route task prompt_n prompt_ms decode_ms message_sha256 rounds accepted proposed draft_ms_per_round verify_ms_per_round'.split())
    for i, enabled in enumerate([True, False, False, True], 1):
        rows = measure('IQ4_XS', 'normal', cvec=args.cvec, rows16=enabled)
        (OUT / 'IQ4_XS-normal.log').rename(OUT / f'{name}-{i}.log')
        if i == 1:
            reference = rows
        for row in rows:
            writer.writerow([i, row[0], 'rows16' if enabled else 'normal', *row[2:]])
        f.flush()
        print(i, enabled, round(765000 / sum(r[5] for r in rows), 2), 'tok/s', flush=True)
        matches = sum(a[6] == b[6] for a, b in zip(rows, reference, strict=True))
        print('message matches vs trial 1', matches, '/ 3', flush=True)
