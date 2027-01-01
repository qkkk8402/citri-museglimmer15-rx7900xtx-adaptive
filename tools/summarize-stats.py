#!/usr/bin/env python3
"""Summarize adaptive JSONL logs without printing request content."""
import argparse
from collections import Counter
import json
from pathlib import Path


def ratio(a, b):
    return f"{a / b:.2f}" if b else "-"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--top", type=int, default=5, help="largest prefill times to show")
    args = parser.parse_args()
    seen, instances = set(), set()
    decisions, reasons, totals = Counter(), Counter(), Counter()
    slow, first_tokens = [], []
    invalid = duplicates = 0
    with args.log.open("rb") as stream:
        for line, raw in enumerate(stream, 1):
            try:
                row = json.loads(raw)
            except (ValueError, UnicodeError):
                invalid += 1
                continue
            if not isinstance(row, dict) or not isinstance(row.get("id"), str):
                invalid += 1
                continue
            if row["id"] in seen:
                duplicates += 1
                continue
            seen.add(row["id"])
            if row.get("instance_id"):
                instances.add(row["instance_id"])
            reasons[row["finish_reason"]] += 1
            t = row.get("timings")
            if not t:
                continue
            totals["completed"] += 1
            for key in ("prompt_n", "cache_n", "prompt_ms", "predicted_n", "predicted_ms"):
                totals[key] += t[key]
            totals["steps"] += max(t["predicted_n"] - 1, 0)
            s = t.get("speculative", {})
            for name in ("dflash2", "context_ngram"):
                for key in ("rounds", "accepted", "deferred"):
                    totals[name, key] += s.get(name, {}).get(key, 0)
            totals["rounds"] += s.get("rounds", 0)
            phases = row.get("phases", {})
            if "first_token_ms" in phases:
                first_tokens.append(phases["first_token_ms"])
            c = row.get("cache", {})
            decisions[c.get("decision", "unknown")] += 1
            totals["recomputed"] += c.get("recomputed_n", 0)
            totals["compared"] += c.get("best_common_n") is not None
            if args.top > 0:
                slow.append((t["prompt_ms"], line, t["prompt_n"], t["cache_n"],
                             c.get("best_common_n"), c.get("system_changed"), c.get("decision")))
                slow.sort(reverse=True)
                del slow[args.top:]
    a = totals
    print(f"Requests {len(seen)}, completed {a['completed']}, instances {len(instances)}, "
          f"invalid lines {invalid}, duplicates {duplicates}")
    print("Finish", dict(reasons))
    print(f"Prefill {a['prompt_ms']/1000:.2f} s, decode {a['predicted_ms']/1000:.2f} s, "
          f"output {a['predicted_n']}, {ratio(1000*a['steps'], a['predicted_ms'])} tok/s")
    print("Cache reuse %", ratio(100*a["cache_n"], a["cache_n"]+a["prompt_n"]))
    if first_tokens:
        first_tokens.sort()
        print("First token ms (p50, p95)", *(first_tokens[(len(first_tokens)*p-1)//100] for p in (50, 95)))
    print("Cache decisions", dict(decisions))
    if a["compared"]:
        print("Matching tokens recomputed", a["recomputed"], "across", a["compared"], "comparisons")
    for name in ("dflash2", "context_ngram"):
        rounds = a[name, "rounds"]
        print(name, "rounds", rounds, "accepted/round", ratio(a[name, "accepted"], rounds))
    print("Copy %", ratio(100*a["context_ngram", "rounds"], a["rounds"]),
          "deferred", a["context_ngram", "deferred"])
    if slow:
        print("line  prefill_ms  fresh  cached  best_common  system_changed  decision")
        for ms, line, fresh, cached, common, changed, decision in slow:
            print(line, round(ms, 1), fresh, cached, *("-" if v is None else v
                                                      for v in (common, changed, decision)))


if __name__ == "__main__":
    main()
