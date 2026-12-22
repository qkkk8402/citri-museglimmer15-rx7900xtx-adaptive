#!/usr/bin/env bash
set -euo pipefail
start_dir=$PWD
if [[ ${1:-} == --no-models-autoload ]]; then
    exec node "$(dirname "$0")/router.mjs" "${@:2}"
fi
cd "$(dirname "$0")"
source portable-env.sh
weights="${WEIGHTS_DIR:-$PWD/models}"
if [[ -z ${WEIGHTS_DIR:-} && ! -d "$weights" && -d /usr/local/share/llm-model/muse-glimmer-1.5 ]]; then
    weights=/usr/local/share/llm-model/muse-glimmer-1.5
fi
if [[ $weights != /* ]]; then weights="$start_dir/$weights"; fi
if [[ -n ${MMPROJ:-} && $MMPROJ != /* ]]; then export MMPROJ="$start_dir/$MMPROJ"; fi
target="$weights/Muse-Glimmer-1.5-30B-UD-Q4_K_XL.gguf"
draft="$weights/dflash-Muse-Glimmer-1.5-30B-Q4_K_M.gguf"
for file in "$target" "$draft"; do
    [[ -s "$file" ]] || { echo "Missing model: $file. Set WEIGHTS_DIR." >&2; exit 1; }
done
case "${MODE:-adaptive}" in
    adaptive) engine=build/adaptive/lib ;;
    fixed) engine=build/engine/lib ;;
    *) echo 'MODE must be adaptive or fixed' >&2; exit 2 ;;
esac
export PORT=${PORT:-18653} CITRI_XTX_KEEP=1 CITRI_XTX_TAILS=1 CITRI_WIDE_MIN=0.65
export CITRI_XTX_SPV="$PWD/build/optimized" CITRI_TILE_ROWS=64 CITRI_TILE_TOKENS=128
export CITRI_RING_SLACK=512 CITRI_MUSE_VERIFY_ROWS=1 OMP_THREAD_LIMIT=2 OMP_NUM_THREADS=2
# Refusal-direction control vector (abliteration projection h -= s*(h.v)*v).
# On by default when the converted GGUF exists; CITRI_CVEC='' disables it,
# CITRI_CVEC_SCALE rescales the projection (1.0 = full projection).
cvec_default="$HOME/llm-model/control-vectors/Muse-Glimmer-1.5-30B-refusal-direction-standard.gguf"
if [[ -z ${CITRI_CVEC+set} && -s $cvec_default ]]; then
    export CITRI_CVEC="$cvec_default"
fi
export CITRI_CVEC="${CITRI_CVEC-}" CITRI_CVEC_SCALE="${CITRI_CVEC_SCALE:-1.0}"
for suffix in '' _swiglu; do
    for width in 2 4 8; do
        [[ -s "$CITRI_XTX_SPV/muse_verify_rows${suffix}$width.spv" ]] || { echo 'Run ./build.sh first' >&2; exit 1; }
    done
done
mkdir -p work/tmp
export TMPDIR="$PWD/work/tmp"
exec taskset -c "${CPUS:-2-5}" ruby3.3 --disable-gems -I"$engine" -Ibuild/core -Ibuild/deps/lib server.rb "$target" "$draft" "$@"
