#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
root=$PWD
source portable-env.sh

read -r revision checksum < engine.lock
archive="$root/build/engine-$revision.tar.gz"
printf '%s  %s\n' "$checksum" "$archive" | sha256sum -c -

mkdir -p work
export TMPDIR="$root/work"
scratch=$(mktemp -d "$TMPDIR/upstream-shaders.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT

prefix="citri-museglimmer15-rx7900xtx-$revision"
rules=ext/citri/engine/museglimmer15/rx7900xtx
tar -xzf "$archive" -C "$scratch" --strip-components=1 \
    "$prefix/shaders" "$prefix/$rules/shaders.mk" "$prefix/$rules/relax-shared-memory.rb"

cd "$scratch"
targets=(
    build/muse_matrix_int8_64.spv
    build/muse_matrix_swiglu_64.spv
    build/muse_verify_int8.spv
    build/muse_verify_swiglu.spv
    build/muse_verify_f16.spv
)
make -f "$rules/shaders.mk" RUBY=ruby3.3 -j "${JOBS:-6}" "${targets[@]}"
for shader in "${targets[@]}"; do
    spirv-val --target-env vulkan1.3 "$shader"
done

output="$root/build/optimized/upstream"
mkdir -p "$output"
cp -- "${targets[@]}" "$output/"
