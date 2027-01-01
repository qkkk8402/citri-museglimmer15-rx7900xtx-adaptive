#!/usr/bin/env bash
set -euo pipefail
start_dir=$PWD
script_dir=$(cd -- "$(dirname -- "$0")" && pwd)
local_opt_patches=()
if [[ -f "$script_dir/scripts/engine-patches.sh" ]]; then
    # shellcheck source=scripts/engine-patches.sh
    source "$script_dir/scripts/engine-patches.sh"
fi

usage() {
    cat <<'EOF'
Usage: ./serve.sh [OPTIONS]

Start a local Muse Glimmer 1.5 API server.

  --weights-dir DIR      Directory containing the target and draft GGUFs (WEIGHTS_DIR)
  --quant QUANT         Q4_K_XL (default), Q5_K_M, or IQ4_XS (TARGET_QUANT)
  --mode adaptive|fixed  DFlash mode (MODE, default adaptive)
  --port PORT           Loopback port 1024–65535 (PORT, default 18653)
  --cpus LIST           CPU affinity for taskset (CPUS, default 2-5)
  --checkpoints MODE    Extra cache checkpoints: default, image, 16k (CITRI_CHECKPOINTS)
  --slot-save-mode MODE full (default), compact or adaptive (CITRI_SLOT_SAVE_MODE)
  --slot-save-path DIR  Enable session save/restore in an existing directory (CITRI_SLOT_SAVE_PATH)
  --parallel N          Requests taking turns on the GPU (CITRI_PARALLEL, default 1)
  --cache-size MIB      Host prompt cache budget (CITRI_CACHE_SIZE, default 4096)
  --context-size N      Maximum context tokens (CONTEXT_SIZE, default 131072)
  --vision MODE         auto, gpu, cpu or off (VISION, default auto)
  --mmproj FILE         Use a specific vision projector (MMPROJ)
  --response-info MODE   API metadata: minimal, standard (default), full (CITRI_RESPONSE_INFO)
  --dflash-stats        Include speculative decoding stats in final timings (CITRI_DFLASH_STATS=1)
  --dflash-stats-log FILE  Append one JSON line per completion (CITRI_DFLASH_STATS_LOG)
  --stats-log FILE      Log DFlash, request, latency and cache diagnostics (server only)
  --cache-stats         Add diagnostics to --dflash-stats-log (CITRI_CACHE_STATS=1)
  --opt LIST            Enable opt-in local patches (comma-separated, all, or none; repeatable)
  --no-models-autoload  Start the router and wait for POST /models/load
  --cvec-mode project   Enable control-vector projection
  --control-vector FILE
  --control-vector-scaled FILE:SCALE
  --control-vector-layer-range FIRST LAST
  -h, --help            Show this help
EOF
    if (( ${#local_opt_patches[@]} > 0 )); then
        printf '\nOpt-in local patches (default off; enable via --opt NAME[,...] or --opt all):\n'
        local entry opt stem env_var desc
        for entry in "${local_opt_patches[@]}"; do
            IFS=: read -r opt stem env_var desc <<< "$entry"
            printf '  %-20s  %s (%s)\n' "$opt" "$desc" "$env_var"
        done
    fi
    cat <<'EOF'

Command-line settings override their environment variables.
Relative weights and projector paths are resolved from the caller's directory.
Relative control-vector paths are resolved from the directory containing serve.sh.
EOF
}

argument_error() {
    printf '%s\nSee ./serve.sh --help.\n' "$1" >&2
    exit 2
}

apply_opt_list() {
    local list=$1 item entry opt stem env_var desc found
    [[ -n $list ]] || argument_error '--opt requires a patch name, all, or none'
    [[ $list != ,* && $list != *, && $list != *,,* ]] || argument_error "Empty entry in --opt '$list'"
    local items=()
    IFS=, read -r -a items <<< "$list"
    for item in "${items[@]}"; do
        case "$item" in
            all)
                for entry in "${local_opt_patches[@]}"; do
                    IFS=: read -r opt stem env_var desc <<< "$entry"
                    export "$env_var=1"
                done
                ;;
            none)
                for entry in "${local_opt_patches[@]}"; do
                    IFS=: read -r opt stem env_var desc <<< "$entry"
                    export "$env_var=0"
                done
                ;;
            *)
                found=0
                for entry in "${local_opt_patches[@]}"; do
                    IFS=: read -r opt stem env_var desc <<< "$entry"
                    if [[ $opt == "$item" ]]; then
                        export "$env_var=1"
                        found=1
                        break
                    fi
                done
                (( found )) || argument_error "Unknown --opt '$item'"
                ;;
        esac
    done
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
        --cache-stats) export CITRI_CACHE_STATS=1 ;;
        --dflash-stats) export CITRI_DFLASH_STATS=1 ;;
        --opt)
            if [[ -z ${2:-} || $2 == -* ]]; then
                argument_error 'Missing value for --opt'
            fi
            apply_opt_list "$2"
            shift
            ;;
        --opt=*)
            apply_opt_list "${1#--opt=}"
            ;;
        --weights-dir|--quant|--mode|--port|--cpus|--parallel|--checkpoints|--slot-save-path|--slot-save-mode|--response-info|--cache-size|--context-size|--vision|--mmproj|--dflash-stats-log|--stats-log)
            case "$1" in
                --weights-dir) setting=WEIGHTS_DIR ;;
                --quant) setting=TARGET_QUANT ;;
                --mode) setting=MODE ;;
                --port) setting=PORT ;;
                --cpus) setting=CPUS ;;
                --response-info) setting=CITRI_RESPONSE_INFO ;;
                --checkpoints) setting=CITRI_CHECKPOINTS ;;
                --slot-save-mode) setting=CITRI_SLOT_SAVE_MODE ;;
                --slot-save-path) setting=CITRI_SLOT_SAVE_PATH ;;
                --parallel) setting=CITRI_PARALLEL ;;
                --cache-size) setting=CITRI_CACHE_SIZE ;;
                --context-size) setting=CONTEXT_SIZE ;;
                --vision) setting=VISION ;;
                --mmproj) setting=MMPROJ ;;
                --stats-log) export CITRI_CACHE_STATS=1; setting=CITRI_DFLASH_STATS_LOG ;;
                --dflash-stats-log) setting=CITRI_DFLASH_STATS_LOG ;;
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

export CITRI_RESPONSE_INFO=${CITRI_RESPONSE_INFO-standard}
case "$CITRI_RESPONSE_INFO" in
    minimal|standard|full) ;;
    *) argument_error '--response-info must be minimal, standard or full' ;;
esac
export CITRI_CHECKPOINTS=${CITRI_CHECKPOINTS-default}
case "$CITRI_CHECKPOINTS" in
    default|image|16k) ;;
    *) argument_error '--checkpoints must be default, image or 16k' ;;
esac
export CITRI_SLOT_SAVE_MODE=${CITRI_SLOT_SAVE_MODE-full}
case "$CITRI_SLOT_SAVE_MODE" in
    full|compact|adaptive) ;;
    *) argument_error '--slot-save-mode must be full, compact or adaptive' ;;
esac
export CITRI_CACHE_SIZE=${CITRI_CACHE_SIZE-4096}
[[ $CITRI_CACHE_SIZE =~ ^(0|[1-9][0-9]*)$ ]] || argument_error '--cache-size must be a nonnegative integer in MiB'
export CITRI_PARALLEL=${CITRI_PARALLEL-1}
[[ $CITRI_PARALLEL =~ ^[1-9][0-9]*$ ]] || argument_error '--parallel must be a positive integer'
export TARGET_QUANT=${TARGET_QUANT:-Q4_K_XL}
case "$TARGET_QUANT" in
    Q4_K_XL|Q5_K_M|IQ4_XS) ;;
    *) argument_error '--quant must be Q4_K_XL, Q5_K_M, or IQ4_XS' ;;
esac
case "${MODE:-adaptive}" in
    adaptive|fixed) engine=build/engine/lib ;;
    *) argument_error 'MODE must be adaptive or fixed' ;;
esac
case "${VISION-auto}" in
    auto|gpu|cpu|off) ;;
    *) argument_error 'VISION must be auto, gpu, cpu or off' ;;
esac
[[ ${CITRI_CACHE_STATS:-0} =~ ^[01]$ ]] || argument_error "CITRI_CACHE_STATS must be 0 or 1"
if [[ ${CITRI_CACHE_STATS:-0} == 1 && -z ${CITRI_DFLASH_STATS_LOG:-} ]]; then
    argument_error '--cache-stats requires --dflash-stats-log FILE or --stats-log FILE'
fi
[[ ${CITRI_DFLASH_STATS:-0} =~ ^[01]$ ]] || argument_error "CITRI_DFLASH_STATS must be 0 or 1"
if [[ -n ${CITRI_DFLASH_STATS_LOG:-} && $CITRI_DFLASH_STATS_LOG != /* ]]; then
    export CITRI_DFLASH_STATS_LOG="$start_dir/$CITRI_DFLASH_STATS_LOG"
fi
if [[ -n ${CITRI_SLOT_SAVE_PATH:-} ]]; then
    if [[ $CITRI_SLOT_SAVE_PATH != /* ]]; then export CITRI_SLOT_SAVE_PATH="$start_dir/$CITRI_SLOT_SAVE_PATH"; fi
    [[ -d $CITRI_SLOT_SAVE_PATH && -w $CITRI_SLOT_SAVE_PATH && -x $CITRI_SLOT_SAVE_PATH ]] ||
        argument_error '--slot-save-path requires an existing writable directory'
fi
opt_status=()
for entry in "${local_opt_patches[@]}"; do
    IFS=: read -r opt _ env_var _ <<< "$entry"
    value=${!env_var:-0}
    [[ $value == 0 || $value == 1 ]] || argument_error "$env_var must be 0 or 1"
    export "$env_var=$value"
    opt_status+=("$opt=$value")
done
export CITRI_OPT_IN_STATUS="${opt_status[*]}"
if (( router )); then
    command -v node >/dev/null || { echo 'The router requires Node.js 22.19 or later.' >&2; exit 1; }
    exec node "$script_dir/server/router.mjs" "${backend_args[@]}"
fi
cd "$script_dir"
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
source scripts/portable-env.sh
export PORT=${PORT:-18653}
export CITRI_MUSE_VERIFY_ROWS=${CITRI_MUSE_VERIFY_ROWS:-1} OMP_THREAD_LIMIT=4 OMP_NUM_THREADS=2
mkdir -p work/tmp
export TMPDIR="$PWD/work/tmp"
exec taskset -c "${CPUS:-2-5}" ruby3.3 --disable-gems -I"$engine" -Ibuild/core -Ibuild/deps/lib server/server.rb "$target" "$draft" "${backend_args[@]}"
