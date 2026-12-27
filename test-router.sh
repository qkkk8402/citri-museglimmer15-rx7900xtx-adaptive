#!/usr/bin/env bash
set -euo pipefail
project_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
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
printf '%s\0' "$PWD" "$WEIGHTS_DIR" "$MMPROJ" "$PORT" "$CITRI_CVEC" "$CITRI_CVEC_SCALE" "$@" > "$ROUTER_TEST_OUTPUT"
printf '%s\0' "${MODE:-}" "${VISION:-}" "${CPUS:-}" "${CONTEXT_SIZE:-}" "$TARGET_QUANT" > "$ROUTER_TEST_OUTPUT.config"
STUB
chmod +x "$fixture/bin/node"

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
printf '%s\0' "$PWD" "$WEIGHTS_DIR" "$MMPROJ" "$PORT" "$CITRI_CVEC" "$CITRI_CVEC_SCALE" "$launcher_dir/router.mjs" "${args[@]}" > "$fixture/expected"

check_router() {
    local position=$1
    shift
    rm -f -- "$ROUTER_TEST_OUTPUT"
    if ! "$launcher_dir/serve.sh" "$@" || ! cmp "$fixture/expected" "$ROUTER_TEST_OUTPUT"; then
        printf 'Router invocation failed with --no-models-autoload at %s\n' "$position" >&2
        exit 1
    fi
}

check_router 'the beginning' --no-models-autoload "${args[@]}"
check_router 'the end' "${args[@]}" --no-models-autoload
check_router 'the middle' "${args[@]:0:2}" --no-models-autoload "${args[@]:2}"

printf '%s\0' "$PWD" 'other models' 'other projectors/vision.gguf' 19877 "$CITRI_CVEC" "$CITRI_CVEC_SCALE" "$launcher_dir/router.mjs" "${args[@]}" > "$fixture/expected"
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
CITRI_BACKPORTS=invalid check_invalid
CITRI_CU_TILE64=2 check_invalid
CITRI_AGENT_TAIL16=2 check_invalid
CITRI_REUSE_ZEROES=2 check_invalid
CITRI_RETUNE_VERIFY=2 check_invalid
check_invalid --port 65536
check_invalid --context-size 0
check_invalid --quant unknown
check_invalid --mode other
check_invalid --vision other
check_invalid --weights-dir

cp -- "$project_dir/portable-env.sh" "$launcher_dir/"
mkdir -p "$launcher_dir"/{sysroot/usr/bin,build/engine/lib,build/optimized} "$caller_dir/other models"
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
printf '%s\0' "$PWD" "$MMPROJ" "$PORT" "$VISION" "$CONTEXT_SIZE" "$@" > "$ROUTER_TEST_OUTPUT"
printf '%s' "$CITRI_GATE_BESIDE$CITRI_TOOL_NAMESPACE$CITRI_CU_TILE64$CITRI_XTX_TAILS$CITRI_VERIFY_OPT$CITRI_LOCAL_SAMPLING$CITRI_MUSE_VERIFY_ROWS" > "$ROUTER_TEST_OUTPUT.switches"
printf '%s' "$CITRI_AGENT_TAIL16$CITRI_REUSE_ZEROES$CITRI_RETUNE_VERIFY" >> "$ROUTER_TEST_OUTPUT.switches"
STUB
chmod +x "$fixture/bin/taskset"
printf '%s\0' "$launcher_dir" "$caller_dir/other projectors/vision.gguf" 19877 cpu 65536 \
    -c 0-1 ruby3.3 --disable-gems -Ibuild/engine/lib -Ibuild/core -Ibuild/deps/lib \
    server.rb "$target" "$draft" "${args[@]}" > "$fixture/expected"
"$launcher_dir/serve.sh" --mode fixed --vision cpu --port 19877 \
    --weights-dir 'other models' --mmproj 'other projectors/vision.gguf' --cpus 0-1 --context-size 65536 "${args[@]}"
cmp "$fixture/expected" "$ROUTER_TEST_OUTPUT"

(
    unset CITRI_BACKPORTS CITRI_GATE_BESIDE CITRI_TOOL_NAMESPACE CITRI_CU_TILE64 CITRI_XTX_TAILS CITRI_VERIFY_OPT CITRI_LOCAL_SAMPLING CITRI_MUSE_VERIFY_ROWS
    unset CITRI_AGENT_TAIL16 CITRI_REUSE_ZEROES CITRI_RETUNE_VERIFY
    launch=("$launcher_dir/serve.sh" --mode fixed --weights-dir 'other models')
    "${launch[@]}"
    [[ $(<"$ROUTER_TEST_OUTPUT.switches") == 1111111111 ]]
    CITRI_BACKPORTS=0 "${launch[@]}"
    [[ $(<"$ROUTER_TEST_OUTPUT.switches") == 0000011000 ]]
    CITRI_BACKPORTS=0 CITRI_CU_TILE64=1 "${launch[@]}"
    [[ $(<"$ROUTER_TEST_OUTPUT.switches") == 0010011000 ]]
    CITRI_BACKPORTS=0 CITRI_AGENT_TAIL16=1 CITRI_REUSE_ZEROES=1 CITRI_RETUNE_VERIFY=1 "${launch[@]}"
    [[ $(<"$ROUTER_TEST_OUTPUT.switches") == 0000011111 ]]
    CITRI_XTX_TAILS=0 CITRI_MUSE_VERIFY_ROWS=0 CITRI_LOCAL_SAMPLING=0 "${launch[@]}"
    [[ $(<"$ROUTER_TEST_OUTPUT.switches") == 1110100111 ]]
    CITRI_AGENT_TAIL16=0 CITRI_REUSE_ZEROES=0 CITRI_RETUNE_VERIFY=0 "${launch[@]}"
    [[ $(<"$ROUTER_TEST_OUTPUT.switches") == 1111111000 ]]
)

iq="${target/Q4_K_XL/IQ4_XS}"
printf fixture > "$iq"
TARGET_QUANT=IQ4_XS "$launcher_dir/serve.sh" --mode fixed --weights-dir 'other models' "${args[@]}"
grep -Fzxq "$iq" "$ROUTER_TEST_OUTPUT"

printf 'Launcher tests passed\n'
