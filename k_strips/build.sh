#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/portable-env.sh
mkdir -p build/optimized work/tmp
export TMPDIR="$PWD/work/tmp"

inc="build/engine/shaders"
relax="build/engine/ext/citri/engine/museglimmer15/rx7900xtx/relax-shared-memory.rb"
[[ -f "$inc/private_words.glsl" && -f "$relax" ]] ||
    { echo 'Missing build/engine shader helpers. Run scripts/fetch.sh first.' >&2; exit 1; }

cc -O3 -march=native -fopenmp -shared -fPIC -Wall -Wextra \
    -I"$sysroot/usr/include/ruby-3.3.0" \
    -I"$sysroot/usr/include/x86_64-linux-gnu/ruby-3.3.0" \
    k_strips/k_strips.c -o build/optimized/k_strips.so

for t in 1 2 4 8; do
    glslc -I"$inc" --target-env=vulkan1.3 -DTOKENS="$t" -O \
        k_strips/muse_k_rows.comp -o "build/optimized/muse_k_rows${t}.spv"
    glslc -I"$inc" --target-env=vulkan1.3 -DSWIGLU -DTOKENS="$t" -O \
        k_strips/muse_k_rows.comp -o "build/optimized/muse_k_rows_swiglu${t}.spv"
done

build_relaxed() {
    local src=$1 out=$2
    shift 2
    local strict="work/tmp/$(basename "$out").strict"
    glslc -I"$inc" --target-env=vulkan1.3 "$@" -O "$src" -o "$strict"
    ruby3.3 --disable-gems "$relax" "$strict" "$out"
    rm -f "$strict"
}

build_relaxed k_strips/muse_k_verify_int8.comp build/optimized/muse_k_verify_int8.spv
build_relaxed k_strips/muse_k_verify_int8.comp build/optimized/muse_k_verify_swiglu.spv -DSWIGLU
build_relaxed k_strips/muse_k_matrix_int8.comp build/optimized/muse_k_matrix_int8.spv
build_relaxed k_strips/muse_k_matrix_int8.comp build/optimized/muse_k_matrix_swiglu.spv -DSWIGLU

for spv in build/optimized/muse_k_*.spv; do
    spirv-val --target-env vulkan1.3 "$spv"
done
