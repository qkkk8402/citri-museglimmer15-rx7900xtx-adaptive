"""Validate and compare IQ4 decode benchmark trials."""

import argparse
from collections import defaultdict
import csv
import math
from pathlib import Path
import re


TASKS = {1, 2, 3}
DECODE_TOKENS_PER_TASK = 255  # Exclude each response’s first token.
COUNTS = ('rounds', 'accepted', 'proposed')
TIMINGS = ('decode_ms', 'draft_ms_per_round', 'verify_ms_per_round')
REQUIRED = {'trial', 'quant', 'route', 'task', 'message_sha256', *COUNTS, *TIMINGS}


def read_trials(path):
    trials = defaultdict(dict)
    routes = {}
    reference = {}
    with path.open(newline='') as source:
        reader = csv.DictReader(source)
        missing = REQUIRED.difference(reader.fieldnames or ())
        if missing:
            raise ValueError('missing columns: ' + ', '.join(sorted(missing)))
        for row in reader:
            try:
                trial, task = int(row['trial']), int(row['task'])
                rounds, accepted, proposed = (int(row[key]) for key in COUNTS)
                decode, draft, verify = (float(row[key]) for key in TIMINGS)
                route, digest = row['route'], row['message_sha256']
                if row['quant'] != 'IQ4_XS' or not route:
                    raise ValueError('expected IQ4_XS and a route')
                if trial < 1 or task not in TASKS or task in trials[trial]:
                    raise ValueError(f'invalid or duplicate trial {trial}, task {task}')
                if routes.setdefault(trial, route) != route:
                    raise ValueError(f'trial {trial} uses multiple routes')
                if rounds <= 0 or not 0 <= accepted <= proposed:
                    raise ValueError('invalid round or acceptance counts')
                if not all(math.isfinite(t) and t >= 0 for t in (decode, draft, verify)) or decode == 0:
                    raise ValueError('invalid timings')
                if not re.fullmatch(r'[0-9a-fA-F]{64}', digest or ''):
                    raise ValueError('invalid message SHA-256')
                signature = (digest.lower(), rounds, accepted, proposed)
                first_trial, expected = reference.setdefault(task, (trial, signature))
                if signature != expected:
                    changed = ', '.join(key for key, a, b in
                                        zip(('message_sha256', *COUNTS), signature, expected)
                                        if a != b)
                    raise ValueError(f'trial {trial}, task {task} differs from trial {first_trial}: {changed}')
                trials[trial][task] = (rounds, decode, draft, verify)
            except (TypeError, ValueError) as error:
                raise ValueError(f'line {reader.line_num}: {error}') from error
    if not trials:
        raise ValueError('no trial data')
    by_route = defaultdict(list)
    for trial, tasks in trials.items():
        missing = TASKS.difference(tasks)
        if missing:
            raise ValueError(f'trial {trial} missing tasks {sorted(missing)}')
        by_route[routes[trial]].extend(tasks.values())
    return by_route


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('csv', type=Path)
    args = parser.parse_args()
    try:
        by_route = read_trials(args.csv)
    except (OSError, ValueError, csv.Error) as error:
        parser.error(str(error))

    print('route\ttrials\trounds\tdecode tok/s\tdraft ms/round\tverify ms/round')
    for route, rows in sorted(by_route.items()):
        rounds = sum(row[0] for row in rows)
        decode_rate = DECODE_TOKENS_PER_TASK * len(rows) * 1000 / sum(row[1] for row in rows)
        draft = sum(n * ms for n, _, ms, _ in rows) / rounds
        verify = sum(n * ms for n, _, _, ms in rows) / rounds
        print(f'{route}\t{len(rows) // len(TASKS)}\t{rounds}\t{decode_rate:.2f}\t{draft:.2f}\t{verify:.2f}')
    print('Message hashes and round, accepted, and proposed counts match by task across trials.')


if __name__ == '__main__':
    main()
