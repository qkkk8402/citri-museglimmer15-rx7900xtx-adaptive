"""Trace actual adaptive widths. Compare messages to the uninstrumented run."""
from ablate import ROOT, measure

OUT = ROOT / 'work/verify-gpu'
if __name__ == '__main__':
    OUT.mkdir(parents=True, exist_ok=True)
    for quant in ['IQ4_XS', 'Q4_K_XL']:
        # Use the same engine and model for both runs. The historical
        # bench/data/ablation.csv used a different candidate-selection policy.
        reference = measure(quant, 'normal')
        rows = measure(quant, 'normal', trace_dir=OUT)
        matches = sum(row[6] == base[6] for row, base in zip(rows, reference, strict=True))
        print(quant, 'message matches', matches, '/ 3', flush=True)
        with (OUT / f'{quant}.jsonl').open() as trace:
            rounds = sum('"ticks":' in line for line in trace)
        if rounds != sum(int(row[7]) for row in rows):
            raise ValueError('Missing verification rounds')
