#!/usr/bin/env bash
set -euo pipefail
start_dir=$PWD
usage() {
    cat <<'EOF'
Usage: ./serve.sh [OPTIONS]

Start a local Muse Glimmer 1.5 API server.

  --weights-dir DIR      Directory containing the target and draft GGUFs (WEIGHTS_DIR)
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
        --weights-dir|--mode|--port|--cpus|--context-size|--vision|--mmproj)
            case "$1" in
                --weights-dir) setting=WEIGHTS_DIR ;;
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

case "${MODE:-adaptive}" in
    adaptive) engine=build/adaptive/lib ;;
    fixed) engine=build/engine/lib ;;
    *) argument_error 'MODE must be adaptive or fixed' ;;
esac
case "${VISION-auto}" in
    auto|gpu|cpu|off) ;;
    *) argument_error 'VISION must be auto, gpu, cpu or off' ;;
esac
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
target="$weights/Muse-Glimmer-1.5-30B-UD-Q4_K_XL.gguf"
draft="$weights/dflash-Muse-Glimmer-1.5-30B-Q4_K_M.gguf"
for file in "$target" "$draft"; do
    [[ -f "$file" && -r "$file" && -s "$file" ]] ||
        { echo "Missing or unreadable model: $file. Set --weights-dir or WEIGHTS_DIR." >&2; exit 1; }
done
[[ -x sysroot/usr/bin/ruby3.3 && -d "$engine" ]] || { echo 'Run ./build.sh first.' >&2; exit 1; }
source portable-env.sh
export PORT=${PORT:-18653} CITRI_XTX_KEEP=1 CITRI_XTX_TAILS=1 CITRI_WIDE_MIN=0.65
export CITRI_XTX_SPV="$PWD/build/optimized" CITRI_TILE_ROWS=64 CITRI_TILE_TOKENS=128
export CITRI_RING_SLACK=512 CITRI_MUSE_VERIFY_ROWS=1 OMP_THREAD_LIMIT=2 OMP_NUM_THREADS=2
for suffix in '' _swiglu; do
    for width in 2 4 8; do
        [[ -s "$CITRI_XTX_SPV/muse_verify_rows${suffix}$width.spv" ]] || { echo 'Run ./build.sh first' >&2; exit 1; }
    done
done
mkdir -p work/tmp
export TMPDIR="$PWD/work/tmp"
exec taskset -c "${CPUS:-2-5}" ruby3.3 --disable-gems -I"$engine" -Ibuild/core -Ibuild/deps/lib server.rb "$target" "$draft" "${backend_args[@]}"
