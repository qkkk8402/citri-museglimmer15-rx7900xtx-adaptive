"""Aggregate non-overlapping completion intervals from Vulkan timestamps."""
from collections import Counter
import csv
import json
from verify_gpu import OUT


def profile(quant, detail, totals):
    labels = {}
    counts = Counter()
    spans = Counter()
    elapsed = Counter()
    for line in (OUT / f'{quant}.jsonl').open():
        r = json.loads(line)
        w = r['width']
        if 'labels' in r:
            labels[w, r['group']] = r['labels']
            continue
        counts[w] += 1
        if w == 1:
            continue  # scalar schedule, no extra query pool
        groups = r['ticks']
        prev = groups[0][0]
        spans[w] += groups[-1][-1] - prev
        for group, times in enumerate(groups):
            # Top-of-pipe timestamps overlap preceding work. Attribute each
            # completion delta once, separating gaps between graph groups.
            if times[0] > prev:
                elapsed[w, 'group_gap', '-', '-', '-'] += times[0] - prev
                prev = times[0]
            for (shader, tensors), end in zip(labels[w, group], times[1::2], strict=True):
                if end < prev:
                    raise ValueError('Unordered GPU completions')
                layer = '-'
                names, types = [], []
                for name, kind in tensors:
                    if name.startswith('blk.'):
                        _, layer, name = name.split('.', 2)
                    names.append(name.removesuffix('.weight'))
                    types.append(kind)
                elapsed[w, shader, layer, '+'.join(names) or '-', '+'.join(types) or '-'] += end - prev
                prev = end
    for (w, shader, layer, name, kind), ns in sorted(elapsed.items()):
        detail.writerow([quant, w, counts[w], shader, layer, name, kind, round(ns / counts[w] / 1000, 4)])
    for w, n in sorted(counts.items()):
        if sum(t for key, t in elapsed.items() if key[0] == w) != spans[w]:
            raise ValueError('GPU span mismatch')
        totals.writerow([quant, w, n, round(spans[w] / n / 1e6, 4) if w > 1 else ''])
        if w in (8, 12, 16):
            times = Counter()
            for (width, shader, layer, name, kind), ns in elapsed.items():
                if width == w:
                    times[shader, name, kind] += ns / n / 1e6
            print(quant, w, [(key, round(ms, 2)) for key, ms in times.most_common(6)])


if __name__ == '__main__':
    with (OUT / 'dispatch.csv').open('w') as d, (OUT / 'width.csv').open('w') as t:
        detail = csv.writer(d, lineterminator='\n')
        totals = csv.writer(t, lineterminator='\n')
        detail.writerow('quant width rounds shader layer projection format mean_us_per_round'.split())
        totals.writerow('quant width rounds mean_gpu_ms'.split())
        for q in ('IQ4_XS', 'Q4_K_XL'):
            profile(q, detail, totals)
