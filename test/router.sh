#!/usr/bin/env bash
set -euo pipefail
project_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
mkdir -p "$project_dir/work"
fixture=$(mktemp -d "$project_dir/work/test-router.XXXXXX")
trap 'rm -rf -- "$fixture"' EXIT

launcher_dir="$fixture/launcher with spaces"
caller_dir="$fixture/caller with spaces"
mkdir -p "$launcher_dir" "$caller_dir" "$fixture/bin"
cp -- "$project_dir/serve.sh" "$launcher_dir/serve.sh"

cat > "$fixture/bin/node" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s' "$CITRI_CACHE_SIZE" > "$ROUTER_TEST_OUTPUT.cache"
printf '%s' "$CITRI_SLOT_SAVE_MODE" > "$ROUTER_TEST_OUTPUT.save_mode"
printf '%s' "${CITRI_SLOT_SAVE_PATH:-}" > "$ROUTER_TEST_OUTPUT.slots"
printf '%s' "$CITRI_PARALLEL" > "$ROUTER_TEST_OUTPUT.parallel"
printf '%s' "$CITRI_RESPONSE_INFO" > "$ROUTER_TEST_OUTPUT.info"
printf '%s\0' "$PWD" "$WEIGHTS_DIR" "$MMPROJ" "$PORT" "$CITRI_CVEC" "$CITRI_CVEC_SCALE" "$@" > "$ROUTER_TEST_OUTPUT"
printf '%s\0' "${CITRI_DFLASH_STATS_LOG:-}" "${CITRI_CACHE_STATS:-}" > "$ROUTER_TEST_OUTPUT.stats"
printf '%s\0' "${MODE:-}" "${VISION:-}" "${CPUS:-}" "${CONTEXT_SIZE:-}" "$TARGET_QUANT" > "$ROUTER_TEST_OUTPUT.config"
STUB
chmod +x "$fixture/bin/node"

unset CITRI_CACHE_SIZE CITRI_SLOT_SAVE_MODE CITRI_CHECKPOINTS CITRI_PARALLEL CITRI_RESPONSE_INFO CITRI_SLOT_SAVE_PATH
export PATH="$fixture/bin:$PATH"
export ROUTER_TEST_OUTPUT="$fixture/actual"
export WEIGHTS_DIR='models with spaces'
export MMPROJ='projectors with spaces/mmproj.gguf'
export PORT=19876
export TARGET_QUANT=Q4_K_XL
export MODE=adaptive VISION=off CPUS=2-5 CONTEXT_SIZE=131072
export CITRI_CVEC='vectors with spaces/env.gguf'
export CITRI_CVEC_SCALE=0.75
cd -- "$caller_dir"

args=(--cvec-mode project --control-vector-scaled 'vectors with spaces/direction.gguf:0.5' --control-vector-layer-range 2 5)
printf '%s\0' "$PWD" "$WEIGHTS_DIR" "$MMPROJ" "$PORT" "$CITRI_CVEC" "$CITRI_CVEC_SCALE" "$launcher_dir/server/router.mjs" "${args[@]}" > "$fixture/expected"

check_router() {
    local position=$1
    shift
    rm -f -- "$ROUTER_TEST_OUTPUT"
    if ! "$launcher_dir/serve.sh" "$@" || ! cmp "$fixture/expected" "$ROUTER_TEST_OUTPUT"; then
        printf 'Router invocation failed with --no-models-autoload at %s\n' "$position" >&2
        exit 1
    fi
}

check_router 'checkpoints' --no-models-autoload --checkpoints image "${args[@]}"
check_router 'the beginning' --no-models-autoload "${args[@]}"
[[ $(<"$ROUTER_TEST_OUTPUT.parallel") == 1 ]]
[[ ! -s "$ROUTER_TEST_OUTPUT.slots" ]]
[[ $(<"$ROUTER_TEST_OUTPUT.save_mode") == full ]]
[[ $(<"$ROUTER_TEST_OUTPUT.cache") == 4096 ]]
CITRI_CACHE_SIZE=1024 check_router 'cache size' --no-models-autoload --cache-size 8192 "${args[@]}"
[[ $(<"$ROUTER_TEST_OUTPUT.cache") == 8192 ]]
check_router 'compact' --no-models-autoload --slot-save-mode compact "${args[@]}"
[[ $(<"$ROUTER_TEST_OUTPUT.save_mode") == compact ]]
check_router 'adaptive save' --no-models-autoload --slot-save-mode adaptive "${args[@]}"
[[ $(<"$ROUTER_TEST_OUTPUT.save_mode") == adaptive ]]
mkdir 'private slots'
CITRI_SLOT_SAVE_PATH=missing check_router 'slots' --no-models-autoload --slot-save-path 'private slots' "${args[@]}"
[[ $(<"$ROUTER_TEST_OUTPUT.slots") == "$caller_dir/private slots" ]]
CITRI_PARALLEL=4 check_router 'parallel' --no-models-autoload --parallel 2 "${args[@]}"
[[ $(<"$ROUTER_TEST_OUTPUT.parallel") == 2 ]]
[[ $(<"$ROUTER_TEST_OUTPUT.info") == standard ]]
CITRI_RESPONSE_INFO=full check_router 'response-info' --no-models-autoload --response-info minimal "${args[@]}"
[[ $(<"$ROUTER_TEST_OUTPUT.info") == minimal ]]
check_router 'stats options' --no-models-autoload --stats-log 'local stats.jsonl' "${args[@]}"
printf '%s\0' "$caller_dir/local stats.jsonl" 1 > "$fixture/stats.expected"
cmp "$fixture/stats.expected" "$ROUTER_TEST_OUTPUT.stats"
check_router 'the end' "${args[@]}" --no-models-autoload
check_router 'the middle' "${args[@]:0:2}" --no-models-autoload "${args[@]:2}"

printf '%s\0' "$PWD" 'other models' 'other projectors/vision.gguf' 19877 "$CITRI_CVEC" "$CITRI_CVEC_SCALE" "$launcher_dir/server/router.mjs" "${args[@]}" > "$fixture/expected"
printf '%s\0' fixed cpu 0-1 65536 IQ4_XS > "$fixture/expected.config"
check_router 'startup options' --quant IQ4_XS --mode fixed --vision cpu --port 19877 --no-models-autoload \
    --weights-dir 'other models' --mmproj 'other projectors/vision.gguf' --cpus 0-1 --context-size 65536 "${args[@]}"
cmp "$fixture/expected.config" "$ROUTER_TEST_OUTPUT.config"

rm -f -- "$ROUTER_TEST_OUTPUT"
if "$launcher_dir/serve.sh" --no-models-autoload "${args[@]}" --no-models-autoload > "$fixture/duplicate.log" 2>&1 ||
   [[ -e $ROUTER_TEST_OUTPUT ]]; then
    printf 'Duplicate --no-models-autoload must fail before invoking node\n' >&2
    exit 1
fi

"$launcher_dir/serve.sh" --help >/dev/null

check_invalid() {
    local status=0
    "$launcher_dir/serve.sh" --no-models-autoload "$@" > "$fixture/invalid.log" 2>&1 || status=$?
    if (( status != 2 )) || [[ -e $ROUTER_TEST_OUTPUT ]]; then
        printf 'Expected launcher argument error for %s\n' "$*" >&2
        exit 1
    fi
}
check_invalid --response-info
check_invalid --response-info unknown
CITRI_RESPONSE_INFO=bad check_invalid
check_invalid --checkpoints
check_invalid --checkpoints bogus
check_invalid --cache-size
check_invalid --cache-size 12GB
check_invalid --cache-size -1
check_invalid --slot-save-mode
check_invalid --slot-save-mode unknown
check_invalid --slot-save-path
check_invalid --slot-save-path nonexistent
check_invalid --slot-save-path "$launcher_dir/serve.sh"
check_invalid --parallel
check_invalid --parallel 0
check_invalid --parallel -2
check_invalid --parallel 1.5
CITRI_PARALLEL=bad check_invalid
check_invalid --cache-stats
check_invalid --stats-log
check_invalid --port 65536
check_invalid --context-size 0
check_invalid --quant unknown
check_invalid --mode other
check_invalid --vision other
check_invalid --weights-dir

mkdir -p "$launcher_dir"/{scripts,sysroot/usr/bin,build/engine/lib,build/optimized} "$caller_dir/other models"
cp -- "$project_dir/scripts/portable-env.sh" "$launcher_dir/scripts/"
touch "$launcher_dir/sysroot/usr/bin/ruby3.3"
chmod +x "$launcher_dir/sysroot/usr/bin/ruby3.3"
target="$caller_dir/other models/Muse-Glimmer-1.5-30B-UD-Q4_K_XL.gguf"
draft="$caller_dir/other models/dflash-Muse-Glimmer-1.5-30B-Q4_K_M.gguf"
printf fixture > "$target"
printf fixture > "$draft"
for suffix in '' _swiglu; do
    for width in 2 4 8; do
        printf fixture > "$launcher_dir/build/optimized/muse_verify_rows${suffix}$width.spv"
    done
done
cat > "$fixture/bin/taskset" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s' "$CITRI_CACHE_SIZE" > "$ROUTER_TEST_OUTPUT.cache"
printf '%s' "$CITRI_SLOT_SAVE_MODE" > "$ROUTER_TEST_OUTPUT.save_mode"
printf '%s' "${CITRI_SLOT_SAVE_PATH:-}" > "$ROUTER_TEST_OUTPUT.slots"
printf '%s' "$CITRI_PARALLEL" > "$ROUTER_TEST_OUTPUT.parallel"
printf '%s' "$CITRI_RESPONSE_INFO" > "$ROUTER_TEST_OUTPUT.info"
printf '%s\0' "$PWD" "$MMPROJ" "$PORT" "$VISION" "$CONTEXT_SIZE" "$@" > "$ROUTER_TEST_OUTPUT"
printf '%s' "$CITRI_MUSE_VERIFY_ROWS" > "$ROUTER_TEST_OUTPUT.switches"
STUB
chmod +x "$fixture/bin/taskset"
printf '%s\0' "$launcher_dir" "$caller_dir/other projectors/vision.gguf" 19877 cpu 65536 \
    -c 0-1 ruby3.3 --disable-gems -Ibuild/engine/lib -Ibuild/core -Ibuild/deps/lib \
    server/server.rb "$target" "$draft" "${args[@]}" > "$fixture/expected"
"$launcher_dir/serve.sh" --mode fixed --vision cpu --port 19877 \
    --weights-dir 'other models' --mmproj 'other projectors/vision.gguf' --cpus 0-1 --context-size 65536 "${args[@]}"
cmp "$fixture/expected" "$ROUTER_TEST_OUTPUT"

(
    unset CITRI_MUSE_VERIFY_ROWS
    CITRI_SLOT_SAVE_PATH="private slots" CITRI_RESPONSE_INFO=full CITRI_PARALLEL=3 "$launcher_dir/serve.sh" --weights-dir 'other models'
    [[ $(<"$ROUTER_TEST_OUTPUT.slots") == "$caller_dir/private slots" ]]
    [[ $(<"$ROUTER_TEST_OUTPUT.parallel") == 3 ]]
    [[ $(<"$ROUTER_TEST_OUTPUT.info") == full ]]
    "$launcher_dir/serve.sh" --weights-dir 'other models' --parallel 2
    [[ $(<"$ROUTER_TEST_OUTPUT.parallel") == 2 ]]
    launch=("$launcher_dir/serve.sh" --mode fixed --weights-dir 'other models')
    "${launch[@]}"
    [[ $(<"$ROUTER_TEST_OUTPUT.switches") == 1 ]]
    CITRI_MUSE_VERIFY_ROWS=0 "${launch[@]}"
    [[ $(<"$ROUTER_TEST_OUTPUT.switches") == 0 ]]
)

iq="${target/Q4_K_XL/IQ4_XS}"
printf fixture > "$iq"
TARGET_QUANT=IQ4_XS "$launcher_dir/serve.sh" --mode fixed --weights-dir 'other models' "${args[@]}"
grep -Fzxq "$iq" "$ROUTER_TEST_OUTPUT"

q5="${target/Q4_K_XL/Q5_K_M}"
printf fixture > "$q5"
"$launcher_dir/serve.sh" --quant Q5_K_M --mode adaptive --weights-dir 'other models' "${args[@]}"
grep -Fzxq "$q5" "$ROUTER_TEST_OUTPUT"

# Fixture-driven --opt tests (decoupled from actual patches in scripts/engine-patches.sh).
cat > "$launcher_dir/scripts/engine-patches.sh" <<'PATCHES'
local_opt_patches=(
    "alpha:alpha-patch:CITRI_TEST_ALPHA:Enable alpha test optimization"
    "beta:beta-patch:CITRI_TEST_BETA:Enable beta test optimization"
)
PATCHES

help_out=$("$launcher_dir/serve.sh" --help)
grep -Fq 'alpha' <<< "$help_out"
grep -Fq 'Enable alpha test optimization (CITRI_TEST_ALPHA)' <<< "$help_out"
grep -Fq 'beta' <<< "$help_out"
grep -Fq 'Enable beta test optimization (CITRI_TEST_BETA)' <<< "$help_out"

cat > "$fixture/bin/node" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s' "${CITRI_TEST_ALPHA:-unset}${CITRI_TEST_BETA:-unset}" > "$ROUTER_TEST_OUTPUT.opts"
printf '%s' "$CITRI_OPT_IN_STATUS" > "$ROUTER_TEST_OUTPUT.status"
printf '%s\0' "$@" > "$ROUTER_TEST_OUTPUT"
STUB
chmod +x "$fixture/bin/node"

cat > "$fixture/bin/taskset" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s' "${CITRI_TEST_ALPHA:-unset}${CITRI_TEST_BETA:-unset}" > "$ROUTER_TEST_OUTPUT.opts"
printf '%s' "$CITRI_OPT_IN_STATUS" > "$ROUTER_TEST_OUTPUT.status"
printf '%s\0' "$@" > "$ROUTER_TEST_OUTPUT"
STUB
chmod +x "$fixture/bin/taskset"

(
    unset CITRI_TEST_ALPHA CITRI_TEST_BETA
    launch=("$launcher_dir/serve.sh" --mode fixed --weights-dir 'other models')
    "${launch[@]}"
    [[ $(<"$ROUTER_TEST_OUTPUT.opts") == 00 ]]
    [[ $(<"$ROUTER_TEST_OUTPUT.status") == 'alpha=0 beta=0' ]]
    "${launch[@]}" --opt alpha
    [[ $(<"$ROUTER_TEST_OUTPUT.opts") == 10 ]]
    "${launch[@]}" --opt=beta
    [[ $(<"$ROUTER_TEST_OUTPUT.opts") == 01 ]]
    "${launch[@]}" --opt alpha,beta
    [[ $(<"$ROUTER_TEST_OUTPUT.opts") == 11 ]]
    "${launch[@]}" --opt alpha --opt beta
    [[ $(<"$ROUTER_TEST_OUTPUT.opts") == 11 ]]
    "${launch[@]}" --opt all
    [[ $(<"$ROUTER_TEST_OUTPUT.opts") == 11 ]]
    CITRI_TEST_ALPHA=1 CITRI_TEST_BETA=1 "${launch[@]}" --opt none
    [[ $(<"$ROUTER_TEST_OUTPUT.opts") == 00 ]]
    [[ $(<"$ROUTER_TEST_OUTPUT.status") == 'alpha=0 beta=0' ]]
    CITRI_TEST_ALPHA=1 "${launch[@]}"
    [[ $(<"$ROUTER_TEST_OUTPUT.opts") == 10 ]]
    "${launch[@]}" --opt all --opt none --opt beta
    [[ $(<"$ROUTER_TEST_OUTPUT.opts") == 01 ]]
    [[ $(<"$ROUTER_TEST_OUTPUT.status") == 'alpha=0 beta=1' ]]

    # Router path exports opt-in env vars and does not forward --opt to router.mjs.
    rm -f -- "$ROUTER_TEST_OUTPUT" "$ROUTER_TEST_OUTPUT.opts"
    "$launcher_dir/serve.sh" --no-models-autoload --opt alpha,beta "${args[@]}"
    [[ $(<"$ROUTER_TEST_OUTPUT.opts") == 11 ]]
    [[ $(<"$ROUTER_TEST_OUTPUT.status") == 'alpha=1 beta=1' ]]
    ! grep -Fzq -- '--opt' "$ROUTER_TEST_OUTPUT"

    # Invalid --opt values and invalid env values fail with exit code 2.
    rm -f -- "$ROUTER_TEST_OUTPUT"
    CITRI_TEST_ALPHA=2 check_invalid
    check_invalid --opt
    check_invalid --opt=
    check_invalid --opt unknown
    check_invalid --opt alpha,
    check_invalid --opt ,alpha
    check_invalid --opt alpha,,beta

    # Changing only the registry adds and removes entries in the reported options.
    cat > "$launcher_dir/scripts/engine-patches.sh" <<'PATCHES'
local_opt_patches=("gamma-fast:gamma-patch:CITRI_TEST_GAMMA:Enable the new test patch")
PATCHES
    CITRI_OPT_IN_STATUS='alpha=1 beta=1' "${launch[@]}" --opt all
    [[ $(<"$ROUTER_TEST_OUTPUT.status") == 'gamma-fast=1' ]]
)

printf 'Launcher tests passed\n'
