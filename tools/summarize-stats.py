#!/usr/bin/env python3
"""Summarize adaptive JSONL logs without printing request content."""
import argparse
from collections import Counter
import json
from pathlib import Path


def ratio(a, b):
    return f"{a / b:.2f}" if b else "-"


def summarize_slots(path, requests, first_uses):
    events, saves, modes = Counter(), {}, Counter()
    redirected = set()
    with path.open("rb") as stream:
        for raw in stream:
            try:
                event = json.loads(raw)
            except (ValueError, UnicodeError):
                event = None
            if not isinstance(event, dict) or event.get("action") not in ("save", "restore"):
                events["invalid"] += 1
                continue
            action = event["action"]
            if not event.get("success"):
                events[action, "failed"] += 1
                continue
            events[action] += 1
            events[action, "ms"] += event.get("ms", 0)
            sid = event.get("session_id")
            if action == "save":
                if sid:
                    saves[sid] = event.get("request_id")
                if "save_mode" in event:
                    modes[event["save_mode"]] += 1
                    events["kept"] += event["checkpoints_saved"]
                    events["available"] += event["checkpoints_available"]
                    if sid and event["active_slot"] != event["slot"]:
                        redirected.add(sid)
                if event.get("slot_lengths"):
                    events["observed"] += 1
                    events["shorter"] += max(event["slot_lengths"]) > event["tokens"]
            elif sid in saves:
                events["linked"] += 1
                events["source"] += saves[sid] in requests
    for action in ("save", "restore"):
        print("Session", action, "success", events[action], "failed", events[action, "failed"],
              "mean success ms", ratio(events[action, "ms"], events[action]))
    print("Restores linked to save", events["linked"], "with source request", events["source"],
          "first uses linked to save", sum(sid in saves for sid, _ in first_uses))
    if modes:
        print("Save modes", dict(modes), "checkpoints kept", events["kept"], "of", events["available"])
        uses = [n for sid, n in first_uses if sid in redirected]
        print("Alternate slot saves", len(redirected), "first requests seen", len(uses),
              "nonzero reuse", sum(n > 0 for n in uses), "tokens reused", sum(uses))
    if events["observed"]:
        print("Saves with longer alternative slot", events["shorter"], "of", events["observed"])
    if events["invalid"]:
        print("Invalid slot lines", events["invalid"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--top", type=int, default=5, help="largest prefill times to show")
    parser.add_argument("--slots", type=Path, help="session events (default LOG.slots.jsonl)")
    args = parser.parse_args()
    first_uses, roles, drops = [], Counter(), Counter()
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
                if row["instance_id"] not in instances and row.get("startup_ms"):
                    totals["starts"] += 1
                    totals["engine_ms"] += row["startup_ms"]["engine"]
                instances.add(row["instance_id"])
            reasons[row["finish_reason"]] += 1
            c = row.get("cache", {})
            phases = row.get("phases", {})
            req = row.get("request", {})
            if "gpu_wait_ms" in phases:
                totals["gpu_requests"] += 1
                totals["gpu_wait"] += phases["gpu_wait_ms"]
            if "gpu_handoffs" in c:
                totals["scheduled"] += 1
                totals["handoffs"] += c["gpu_handoffs"]
                totals["resume"] += phases.get("gpu_resume_wait_ms", 0)
            if "images_encoded" in c:
                totals["vision"] += 1
                totals["encoded"] += c["images_encoded"]
                totals["image_ms"] += phases.get("image_encode_ms", 0)
            totals["drops"] += c.get("budget_drops", 0)
            drops.update(c.get("dropped_positions", []))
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
            if "first_token_ms" in phases:
                first_tokens.append(phases["first_token_ms"])
            if c.get("recomputed_n", 0) > 0:
                n = c["best_common_n"]
                for start, role in reversed(req.get("message_starts", [])):
                    if start <= n:
                        roles[role] += c["recomputed_n"]
                        break
            restored = c.get("file_restore")
            if restored and "reused_n" in restored:
                first_uses.append((restored.get("session_id"), restored["reused_n"]))
                totals["restores"] += 1
                totals["reused"] += restored["reused_n"]
                totals["restored"] += restored["tokens"]
                totals["misses"] += restored["reused_n"] == 0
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
    if a["starts"]:
        print("Mean engine init ms", ratio(a["engine_ms"], a["starts"]), "over", a["starts"], "instances")
    if a["restores"]:
        print("First requests after restore", a["restores"], "misses", a["misses"],
              "reused tokens", a["reused"], "of", a["restored"])
    slots = args.slots or Path(str(args.log) + ".slots.jsonl")
    if args.slots or slots.is_file():
        summarize_slots(slots, seen, first_uses)
    if a["gpu_requests"]:
        print("Initial GPU wait ms total", round(a["gpu_wait"], 2), "over", a["gpu_requests"], "requests")
    if a["scheduled"]:
        print("GPU handoffs", a["handoffs"], "resume wait ms total", round(a["resume"], 2))
    if a["vision"]:
        print("Image requests", a["vision"], "images encoded", a["encoded"],
              "encode ms total", round(a["image_ms"], 2))
    if a["drops"]:
        print("Checkpoint drops", a["drops"], "frequent positions", drops.most_common(5))
    if roles:
        print("Recomputed tokens grouped by role at common prefix end", dict(roles))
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
