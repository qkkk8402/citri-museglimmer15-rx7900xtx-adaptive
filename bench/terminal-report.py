#!/usr/bin/env python3
"""Summarize Terminal-Bench results.json files at task and run level."""

import argparse
from collections import Counter
import csv
import json
from pathlib import Path


FIELDS = (
    "agent_seconds", "turns", "completion_tokens",
    "api_tok_s", "decode_tok_s", "prefill_tok_s",
)


def trial_totals(trial):
    totals = Counter(
        passed=int(trial.get("success") is True),
        count=1,
        agent_seconds=trial.get("agent_seconds") or 0,
        turns=trial.get("turns") or 0,
    )
    for request in trial.get("requests", []):
        usage = request.get("usage") or {}
        timings = request.get("timings") or {}
        completion = usage.get("completion_tokens")
        if completion is not None:
            totals["completion_tokens"] += completion
            if (seconds := request.get("seconds")) and seconds > 0:
                totals["api_tokens"] += completion
                totals["api_seconds"] += seconds

        if (milliseconds := timings.get("predicted_ms")) and milliseconds > 0:
            predicted = timings.get("predicted_n")
            if predicted is not None:
                totals["decode_tokens"] += max(0, predicted - 1)
                totals["decode_seconds"] += milliseconds / 1000

        if (milliseconds := timings.get("prompt_ms")) and milliseconds > 0:
            # Citri's prompt_n already excludes the cached prefix.
            prompt = timings.get("prompt_n")
            if prompt is None and usage.get("prompt_tokens") is not None:
                cached = (usage.get("prompt_tokens_details") or {}).get("cached_tokens", timings.get("cache_n", 0))
                prompt = max(0, usage["prompt_tokens"] - (cached or 0))
            if prompt is not None:
                totals["prefill_tokens"] += prompt
                totals["prefill_seconds"] += milliseconds / 1000
    return totals


def row_metrics(totals):
    counts = [round(totals["agent_seconds"], 3), totals["turns"], totals["completion_tokens"]]
    rates = [
        round(totals[f"{phase}_tokens"] / totals[f"{phase}_seconds"], 3)
        if totals[f"{phase}_seconds"] else ""
        for phase in ("api", "decode", "prefill")
    ]
    return counts + rates


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("results", nargs="+", type=Path, help="path to each run's results.json")
    parser.add_argument("--output-dir", type=Path, default=Path("work/tb"))
    args = parser.parse_args()
    tasks, runs = [], []
    for path in args.results:
        run = path.parent.name
        totals = Counter()
        for trial in json.loads(path.read_text())["trials"]:
            metrics = trial_totals(trial)
            totals.update(metrics)
            tasks.append([run, trial["task"], bool(metrics["passed"]), *row_metrics(metrics)])
        runs.append([run, totals["passed"], totals["count"], *row_metrics(totals)])

    args.output_dir.mkdir(parents=True, exist_ok=True)
    for name, labels, rows in (
        ("terminal-tasks.csv", ("run", "task", "success"), tasks),
        ("terminal-summary.csv", ("run", "passed", "count"), runs),
    ):
        path = args.output_dir / name
        with path.open("w", newline="") as output:
            writer = csv.writer(output, lineterminator='\n')
            writer.writerow((*labels, *FIELDS))
            writer.writerows(rows)
        print(path)


if __name__ == "__main__":
    main()
