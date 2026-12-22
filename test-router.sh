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
STUB
chmod +x "$fixture/bin/node"

export PATH="$fixture/bin:$PATH"
export ROUTER_TEST_OUTPUT="$fixture/actual"
export WEIGHTS_DIR='models with spaces'
export MMPROJ='projectors with spaces/mmproj.gguf'
export PORT=19876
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

rm -f -- "$ROUTER_TEST_OUTPUT"
if "$launcher_dir/serve.sh" --no-models-autoload "${args[@]}" --no-models-autoload > "$fixture/duplicate.log" 2>&1 ||
   [[ -e $ROUTER_TEST_OUTPUT ]]; then
    printf 'Duplicate --no-models-autoload must fail before invoking node\n' >&2
    exit 1
fi

printf 'Router launcher tests passed\n'
