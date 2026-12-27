#!/usr/bin/env bash
set -euo pipefail
start_dir=$PWD
usage() {
    cat <<'EOF'
Usage: ./serve.sh [OPTIONS]

Start a local Muse Glimmer 1.5 API server.

  --weights-dir DIR      Directory containing the target and draft GGUFs (WEIGHTS_DIR)
  --quant QUANT         Q4_K_XL (default) or IQ4_XS (TARGET_QUANT)
  --mode adaptive|fixed  DFlash mode (MODE, default adaptive)
  --port PORT           Loopback port 1024–65535 (PORT, default 18653)
  --cpus LIST           CPU affinity for taskset (CPUS, default 2-5)
  --context-size N      Maximum context tokens (CONTEXT_SIZE, default 131072)
  --vision MODE         auto, gpu, cpu or off (VISION, default auto)
  --mmproj FILE         Use a specific vision projector (MMPROJ)
  --no-models-autoload  Start the router and wait for POST /models/load
  --cvec-mode project   Enable control-vector projection
  --control-vector FILE
  --control-vector-scaled FILE:SCALE
  --control-vector-layer-range FIRST LAST
  -h, --help            Show this help

Generation settings (0 or 1, default 1):
  CITRI_BACKPORTS       Default for PRs #13, #17 and #20 through #25
  CITRI_GATE_BESIDE     Overlap prefill attention and gate
  CITRI_TOOL_NAMESPACE  Recover namespaced tool calls
  CITRI_CU_TILE64       Use 64-token CU tiles
  CITRI_XTX_TAILS       Use smaller prefill tail batches
  CITRI_VERIFY_OPT      Use optimized verification shaders and gate scheduling
  CITRI_AGENT_TAIL16    Use 16-row verification for supported short prefill tails
  CITRI_REUSE_ZEROES    Reuse zero strings when clearing checkpoint state
  CITRI_RETUNE_VERIFY   Use fixed 19.77/19.97 ms verification estimates
  CITRI_LOCAL_SAMPLING  Default to low reasoning and temperature 0

Experimental adaptive modes:
  CITRI_TREE=1          Experimental best-first policy on both quantizations
  CITRI_IQ4_TREE=1      Upstream tree with IQ4_XS kernels and an eight-row default

Command-line settings override their environment variables.
Relative weights and projector paths are resolved from the caller's directory.
Relative control-vector paths are resolved from the directory containing serve.sh.
EOF
}

argument_error() {
    printf '%s\nSee ./serve.sh --help.\n' "$1" >&2
    exit 2
}

router=0
backend_args=()
while (( $# )); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --no-models-autoload)
            (( router == 0 )) || argument_error 'Duplicate --no-models-autoload'
            router=1
            ;;
        --weights-dir|--quant|--mode|--port|--cpus|--context-size|--vision|--mmproj)
            case "$1" in
                --weights-dir) setting=WEIGHTS_DIR ;;
                --quant) setting=TARGET_QUANT ;;
                --mode) setting=MODE ;;
                --port) setting=PORT ;;
                --cpus) setting=CPUS ;;
                --context-size) setting=CONTEXT_SIZE ;;
                --vision) setting=VISION ;;
                --mmproj) setting=MMPROJ ;;
            esac
            if [[ -z ${2:-} || $2 == -* ]]; then
                argument_error "Missing value for $1"
            fi
            value=$2
            case "$setting" in
                PORT)
                    if [[ ! $value =~ ^[1-9][0-9]{3,4}$ ]] || (( value < 1024 || value > 65535 )); then
                        argument_error '--port must be an integer between 1024 and 65535'
                    fi
                    ;;
                CONTEXT_SIZE)
                    [[ $value =~ ^[1-9][0-9]*$ ]] || argument_error '--context-size must be a positive integer'
                    ;;
            esac
            export "$setting=$value"
            shift
            ;;
        *) backend_args+=("$1") ;;
    esac
    shift
done

export TARGET_QUANT=${TARGET_QUANT:-Q4_K_XL}
case "$TARGET_QUANT" in
    Q4_K_XL|IQ4_XS) ;;
    *) argument_error '--quant must be Q4_K_XL or IQ4_XS' ;;
esac
case "${MODE:-adaptive}" in
    adaptive) engine=build/adaptive/lib ;;
    fixed) engine=build/engine/lib ;;
    *) argument_error 'MODE must be adaptive or fixed' ;;
esac
case "${VISION-auto}" in
    auto|gpu|cpu|off) ;;
    *) argument_error 'VISION must be auto, gpu, cpu or off' ;;
esac
# Individual switches take precedence over the common backport default.
export CITRI_BACKPORTS=${CITRI_BACKPORTS:-1} CITRI_LOCAL_SAMPLING=${CITRI_LOCAL_SAMPLING:-1}
for setting in CITRI_BACKPORTS CITRI_LOCAL_SAMPLING CITRI_GATE_BESIDE CITRI_TOOL_NAMESPACE \
               CITRI_CU_TILE64 CITRI_XTX_TAILS CITRI_VERIFY_OPT CITRI_AGENT_TAIL16 \
               CITRI_REUSE_ZEROES CITRI_RETUNE_VERIFY; do
    value=${!setting:-$CITRI_BACKPORTS}
    [[ $value == 0 || $value == 1 ]] || argument_error "$setting must be 0 or 1"
    export "$setting=$value"
done
if (( router )); then
    command -v node >/dev/null || { echo 'The router requires Node.js 22.19 or later.' >&2; exit 1; }
    exec node "$(dirname "$0")/router.mjs" "${backend_args[@]}"
fi
cd "$(dirname "$0")"
weights="${WEIGHTS_DIR:-$PWD/models}"
if [[ -z ${WEIGHTS_DIR:-} && ! -d "$weights" && -d /usr/local/share/llm-model/muse-glimmer-1.5 ]]; then
    weights=/usr/local/share/llm-model/muse-glimmer-1.5
fi
if [[ $weights != /* ]]; then weights="$start_dir/$weights"; fi
if [[ -n ${MMPROJ:-} && $MMPROJ != /* ]]; then export MMPROJ="$start_dir/$MMPROJ"; fi
target="$weights/Muse-Glimmer-1.5-30B-UD-${TARGET_QUANT}.gguf"
draft="$weights/dflash-Muse-Glimmer-1.5-30B-Q4_K_M.gguf"
for file in "$target" "$draft"; do
    [[ -f "$file" && -r "$file" && -s "$file" ]] ||
        { echo "Missing or unreadable model: $file. Set --weights-dir or WEIGHTS_DIR." >&2; exit 1; }
done
[[ -x sysroot/usr/bin/ruby3.3 && -d "$engine" ]] || { echo 'Run ./build.sh first.' >&2; exit 1; }
source portable-env.sh
export PORT=${PORT:-18653}
export CITRI_XTX_SPV="$PWD/build/optimized"
export CITRI_MUSE_VERIFY_ROWS=${CITRI_MUSE_VERIFY_ROWS:-1} OMP_THREAD_LIMIT=2 OMP_NUM_THREADS=2
if [[ ${CITRI_TREE:-0} == 1 && ${MODE:-adaptive} != adaptive ]]; then
    argument_error 'CITRI_TREE=1 requires adaptive mode'
fi
if [[ ${CITRI_TREE:-0} == 1 && $TARGET_QUANT == IQ4_XS ]]; then
    export CITRI_IQ4_TREE=1
fi
if [[ $TARGET_QUANT == IQ4_XS && ${MODE:-adaptive} == adaptive && ${CITRI_IQ4_TREE:-0} == 1 ]]; then
    export CITRI_IQ4_ROWS16=${CITRI_IQ4_ROWS16:-1}
    export CITRI_XTX_POLL=${CITRI_XTX_POLL:-1}
    if [[ ${CITRI_TREE:-0} != 1 ]]; then export CITRI_TREE_LIMIT8=${CITRI_TREE_LIMIT8:-1}; fi
    export CITRI_IQ4_PREFILL=${CITRI_IQ4_PREFILL:-1}
fi
if [[ $TARGET_QUANT == IQ4_XS && ${MODE:-adaptive} == adaptive && ${CITRI_IQ4_PREFILL:-0} == 1 ]]; then
    for shader in iq4_prefill_{128,192}{,_swiglu}; do
        [[ -s "$CITRI_XTX_SPV/$shader.spv" ]] || { echo "Missing $shader. Run ./build.sh first." >&2; exit 1; }
    done
fi
if [[ $TARGET_QUANT == IQ4_XS && ${MODE:-adaptive} == adaptive && ${CITRI_IQ4_ROWS16:-0} == 1 ]]; then
    for shader in muse_verify_rows16 muse_verify_rows_swiglu16; do
        [[ -s "$CITRI_XTX_SPV/$shader.spv" ]] || { echo "Missing $shader. Run ./build.sh first." >&2; exit 1; }
    done
fi
mkdir -p work/tmp
export TMPDIR="$PWD/work/tmp"
exec taskset -c "${CPUS:-2-5}" ruby3.3 --disable-gems -I"$engine" -Ibuild/core -Ibuild/deps/lib server.rb "$target" "$draft" "${backend_args[@]}"
