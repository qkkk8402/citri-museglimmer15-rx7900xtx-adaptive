#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
source scripts/engine-patches.sh
source scripts/portable-env.sh
mkdir -p build/optimized work/tmp work/cvec
export TMPDIR="$PWD/work/tmp"
src=build/engine/shaders
prepare_cvec_shaders "$src" work/cvec
for suffix in '' _prompt; do
    out="build/optimized/project$suffix.spv"
    glslc -I"$src" --target-env=vulkan1.3 -DMUSE ${suffix:+-DPROMPT} -O work/cvec/project.comp -o "$out"
    spirv-val --target-env vulkan1.3 "$out"
done
glslc -I"$src" --target-env=vulkan1.3 -O work/cvec/norm_scalar.comp -o build/optimized/muse_norm_scalar_project.spv
spirv-val --target-env vulkan1.3 build/optimized/muse_norm_scalar_project.spv
