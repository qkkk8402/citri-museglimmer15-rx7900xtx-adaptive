#!/usr/bin/env bash
# Fast ABBA smoke benchmark for adaptive local opt-in patches:
#   - CITRI_FULL64=1 (full-attention-k64.patch)
#   - CITRI_PENALTY_TREE=1 (penalty-tree.patch)
#
# Usage:
#   bash bench/local_opts.sh [--quick | --full | --precommit]
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/portable-env.sh

profile=quick
for arg in "$@"; do
    case "$arg" in
        --quick) profile=quick ;;
        --full)  profile=full ;;
        --precommit) profile=precommit ;;
        -h|--help)
            echo "Usage: bash bench/local_opts.sh [--quick | --full | --precommit]"
            exit 0
            ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done

mkdir -p work/tmp
out=$(mktemp -d "work/local-opts-bench-${profile}.XXXXXXXX")
printf 'Results: %s\n' "$out"
export TMPDIR="$PWD/work/tmp"
export OMP_NUM_THREADS=4

run_worker() {
    local f64="$1" pt="$2" mode="$3" tag="$4"
    CITRI_FULL64="$f64" CITRI_PENALTY_TREE="$pt" \
        ruby3.3 --disable-gems -Ibuild/engine/lib -Ibuild/core -Ibuild/deps/lib \
        bench/local_opts_worker.rb "$mode" "$tag" "$out/${mode}_${tag}.json" "$profile" 2>"$out/${mode}_${tag}.err"
}

echo "=== 1. VRAM & Placement Check (4K / 32767 / 32768 / 70K / 131K) ==="
run_worker 0 0 vram off
run_worker 1 0 vram full64

if [[ $profile != precommit ]]; then
    echo ""
    echo "=== 2. Prefill ABBA (CITRI_FULL64: 0 -> 1 -> 1 -> 0, profile=$profile) ==="
    run_worker 0 0 prefill b1
    run_worker 1 0 prefill o1
    run_worker 1 0 prefill o2
    run_worker 0 0 prefill b2

    echo ""
    echo "=== 3. Penalty-Tree ABBA (CITRI_PENALTY_TREE: 0 -> 1 -> 1 -> 0, profile=$profile) ==="
    run_worker 0 0 penalty b1
    run_worker 0 1 penalty o1
    run_worker 0 1 penalty o2
    run_worker 0 0 penalty b2
fi

echo ""
echo "=== 4. Combined ABBA (Fixed-History 16K + 2-Turn Cache Reuse: 0/0 -> 1/1 -> 1/1 -> 0/0) ==="
run_worker 0 0 combined b1
run_worker 1 1 combined o1
run_worker 1 1 combined o2
run_worker 0 0 combined b2

if [[ $profile == precommit || $profile == full ]]; then
    echo ""
    echo "=== 5. Long-Generation (1,536 tok) Penalty-Tree ABBA (0 -> 1 -> 1 -> 0) ==="
    run_worker 0 0 longgen b1
    run_worker 0 1 longgen o1
    run_worker 0 1 longgen o2
    run_worker 0 0 longgen b2
fi

echo ""
echo "=== SUMMARY ==="
python3 - "$out" "$profile" <<'PY'
import json, math, os, re, subprocess, sys

out, profile = sys.argv[1], sys.argv[2]

# 1. VRAM
vo = json.load(open(f"{out}/vram_off.json"))["vram_mib"]
vf = json.load(open(f"{out}/vram_full64.json"))["vram_mib"]
print("1) Body Arena VRAM (7 groups, MiB):")
for cap in ["4096", "32767", "32768", "70000", "131072"]:
    d = vf[cap] - vo[cap]
    print(f"   cap={int(cap):>6}: off={vo[cap]:8.2f} -> full64={vf[cap]:8.2f} ({d:+7.2f} MiB)")

if os.path.exists(f"{out}/prefill_b1.json"):
    pb1 = json.load(open(f"{out}/prefill_b1.json"))["cases"]
    pb2 = json.load(open(f"{out}/prefill_b2.json"))["cases"]
    po1 = json.load(open(f"{out}/prefill_o1.json"))["cases"]
    po2 = json.load(open(f"{out}/prefill_o2.json"))["cases"]
    print("\n2) Prefill ABBA (CITRI_FULL64=1 vs 0):")
    for i in range(len(pb1)):
        lbl, n = pb1[i]["label"], pb1[i]["prompt_n"]
        bm = 0.5 * (pb1[i]["prompt_ms"] + pb2[i]["prompt_ms"])
        om = 0.5 * (po1[i]["prompt_ms"] + po2[i]["prompt_ms"])
        print(f"   {lbl:<3} (n={n:5d}): off={bm:8.1f} ms -> full64={om:8.1f} ms ({om-bm:+7.1f} ms, {(om-bm)/bm*100:+5.2f}%)")

if os.path.exists(f"{out}/penalty_b1.json"):
    rb1 = json.load(open(f"{out}/penalty_b1.json"))["runs"]
    rb2 = json.load(open(f"{out}/penalty_b2.json"))["runs"]
    ro1 = json.load(open(f"{out}/penalty_o1.json"))["runs"]
    ro2 = json.load(open(f"{out}/penalty_o2.json"))["runs"]
    print("\n3) Penalty-Tree ABBA (CITRI_PENALTY_TREE=1 vs 0, unseen prompts & seeds):")
    ratios, b_rep, o_rep = [], [], []
    b_tot_ms = o_tot_ms = b_tok = o_tok = 0.0
    b_eog = o_eog = wins = 0
    for i in range(len(rb1)):
        key = f"{rb1[i]['regime']} {rb1[i]['prompt']} s={rb1[i]['seed']}"
        btps = 0.5 * (rb1[i]["decode_tps"] + rb2[i]["decode_tps"])
        otps = 0.5 * (ro1[i]["decode_tps"] + ro2[i]["decode_tps"])
        bms  = 0.5 * (rb1[i]["predicted_ms"] + rb2[i]["predicted_ms"])
        oms  = 0.5 * (ro1[i]["predicted_ms"] + ro2[i]["predicted_ms"])
        ratio = otps / btps
        ratios.append(ratio); wins += int(ratio > 1.0)
        b_tot_ms += bms; o_tot_ms += oms
        b_tok += 0.5 * (rb1[i]["predicted_n"] + rb2[i]["predicted_n"])
        o_tok += 0.5 * (ro1[i]["predicted_n"] + ro2[i]["predicted_n"])
        b_rep.extend([rb1[i]["rep4_pct"], rb2[i]["rep4_pct"]])
        o_rep.extend([ro1[i]["rep4_pct"], ro2[i]["rep4_pct"]])
        b_eog += int(rb1[i]["eog"]) + int(rb2[i]["eog"])
        o_eog += int(ro1[i]["eog"]) + int(ro2[i]["eog"])
        print(f"   {key:<30}: off={btps:6.1f} -> tree={otps:6.1f} tok/s ({(ratio-1)*100:+6.2f}%)")
    geomean = (math.prod(ratios) ** (1.0 / len(ratios)) - 1.0) * 100.0
    print(f"   TOTAL: wins={wins}/{len(ratios)} | geomean={geomean:+.2f}% | decode time: {b_tot_ms/1000:.2f}s -> {o_tot_ms/1000:.2f}s ({(o_tot_ms-b_tot_ms)/b_tot_ms*100:+.2f}%)")

# 4. Combined ABBA (fixed-history 2-turn)
cb1 = json.load(open(f"{out}/combined_b1.json"))["turns"]
cb2 = json.load(open(f"{out}/combined_b2.json"))["turns"]
co1 = json.load(open(f"{out}/combined_o1.json"))["turns"]
co2 = json.load(open(f"{out}/combined_o2.json"))["turns"]
print("\n4) Combined ABBA (Fixed-History 16K Turn 1 + Cache-Reuse Turn 2, BOTH ON vs OFF):")
for idx in range(len(cb1)):
    tn = cb1[idx]["turn"]
    assert cb1[idx]["cache_n"] == co1[idx]["cache_n"] and cb1[idx]["prompt_n"] == co1[idx]["prompt_n"], \
        f"turn {tn} mismatch: {cb1[idx]} vs {co1[idx]}"
    bpf = 0.5 * (cb1[idx]["prompt_ms"] + cb2[idx]["prompt_ms"])
    opf = 0.5 * (co1[idx]["prompt_ms"] + co2[idx]["prompt_ms"])
    bdec = 0.5 * (cb1[idx]["decode_tps"] + cb2[idx]["decode_tps"])
    odec = 0.5 * (co1[idx]["decode_tps"] + co2[idx]["decode_tps"])
    btot = 0.5 * (cb1[idx]["prompt_ms"] + cb1[idx]["predicted_ms"] + cb2[idx]["prompt_ms"] + cb2[idx]["predicted_ms"])
    otot = 0.5 * (co1[idx]["prompt_ms"] + co1[idx]["predicted_ms"] + co2[idx]["prompt_ms"] + co2[idx]["predicted_ms"])
    print(f"   turn {tn} (new={cb1[idx]['prompt_n']}, cached={cb1[idx]['cache_n']} EXACT): pf={bpf:7.1f}->{opf:7.1f} ms ({(opf-bpf)/bpf*100:+5.2f}%) | dec={bdec:5.1f}->{odec:5.1f} tok/s ({(odec/bdec-1)*100:+6.2f}%) | total={btot:7.1f}->{otot:7.1f} ms ({(otot-btot)/btot*100:+5.2f}%)")

# 5. Long-gen (1,536 max_tokens)
if os.path.exists(f"{out}/longgen_b1.json"):
    lb1 = json.load(open(f"{out}/longgen_b1.json"))["runs"]
    lb2 = json.load(open(f"{out}/longgen_b2.json"))["runs"]
    lo1 = json.load(open(f"{out}/longgen_o1.json"))["runs"]
    lo2 = json.load(open(f"{out}/longgen_o2.json"))["runs"]
    INTERVAL_TEST = """
m = IntervalMap()
assert m.query(5) is None
m.set(1, 5, 10)
assert m.query(1) == 10 and m.query(4) == 10 and m.query(5) is None
m.set(2, 4, 20)
assert m.query(1) == 10 and m.query(2) == 20 and m.query(3) == 20 and m.query(4) == 10
m.set(0, 6, 30)
assert m.query(0) == 30 and m.query(5) == 30 and m.query(6) is None
print('PASS')
"""
    def check_py(txt):
        ms = re.findall(r"```(?:python|py)?\s*\n(.*?)```", txt, re.S)
        code = ms[-1] if ms else txt
        try:
            p = subprocess.run([sys.executable, "-c", code + "\n" + INTERVAL_TEST], capture_output=True, text=True, timeout=5)
            return p.returncode == 0 and "PASS" in p.stdout
        except Exception:
            return False

    print("\n5) Long-Generation (max_tokens=1,536) Penalty-Tree ABBA:")
    ratios, b_eog, o_eog, b_rep, o_rep, b_ms_tot, o_ms_tot, b_py, o_py = [], 0, 0, [], [], 0.0, 0.0, [], []
    for i in range(len(lb1)):
        key = f"{lb1[i]['regime']} {lb1[i]['task']}"
        btps = 0.5 * (lb1[i]["decode_tps"] + lb2[i]["decode_tps"])
        otps = 0.5 * (lo1[i]["decode_tps"] + lo2[i]["decode_tps"])
        b_ms_tot += 0.5 * (lb1[i]["predicted_ms"] + lb2[i]["predicted_ms"])
        o_ms_tot += 0.5 * (lo1[i]["predicted_ms"] + lo2[i]["predicted_ms"])
        ratios.append(otps / btps)
        b_eog += int(lb1[i]["eog"]) + int(lb2[i]["eog"])
        o_eog += int(lo1[i]["eog"]) + int(lo2[i]["eog"])
        b_rep.append(lb1[i]["tok_rep4_pct"]); o_rep.append(lo1[i]["tok_rep4_pct"])
        py_s = ""
        if lb1[i]["task"] == "algo_py":
            pb, po = check_py(lb1[i]["content"]), check_py(lo1[i]["content"])
            b_py.append(pb); o_py.append(po)
            py_s = f" | py_test={pb}->{po}"
        print(f"   {key:<24}: tok={lb1[i]['predicted_n']:4d}->{lo1[i]['predicted_n']:4d} | dec={btps:5.1f}->{otps:5.1f} tok/s ({(otps/btps-1)*100:+6.2f}%) | eog={lb1[i]['eog']}->{lo1[i]['eog']} | tok_rep4={lb1[i]['tok_rep4_pct']:4.1f}%->{lo1[i]['tok_rep4_pct']:4.1f}%{py_s}")
    geomean = (math.prod(ratios) ** (1.0 / len(ratios)) - 1.0) * 100.0
    print(f"   LONG-GEN SUMMARY: geomean tok/s={geomean:+.2f}% | total decode time: {b_ms_tot/1000:.2f}s -> {o_ms_tot/1000:.2f}s ({(o_ms_tot-b_ms_tot)/b_ms_tot*100:+.2f}%)")
    print(f"                     natural EOG: {b_eog}/{2*len(lb1)} -> {o_eog}/{2*len(lb1)} | mean tok_rep4: {sum(b_rep)/len(b_rep):.2f}% -> {sum(o_rep)/len(o_rep):.2f}% | algo_py pass: {sum(b_py)}/{len(b_py)} -> {sum(o_py)}/{len(o_py)}")
PY
