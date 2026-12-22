#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
source portable-env.sh
mkdir -p build/optimized work/tmp
export TMPDIR="$PWD/work/tmp"
src=build/engine/shaders
grep -q 'switch(OPCODE) {' "$src/decode.comp"
sed '/switch(OPCODE) {/r project.glsl' "$src/decode.comp" > build/project.comp
for suffix in '' _prompt; do
    out="build/optimized/project$suffix.spv"
    glslc -I"$src" --target-env=vulkan1.3 -DMUSE ${suffix:+-DPROMPT} -O -DSUBGROUP_SUM build/project.comp -o "$out"
    spirv-val --target-env vulkan1.3 "$out"
done
cp "$src/muse_norm_scalar.comp" build/norm_scalar.comp
patch -d build --batch --fuzz=0 -p1 < cvec-norm.patch
glslc -I"$src" --target-env=vulkan1.3 -O build/norm_scalar.comp -o build/optimized/muse_norm_scalar_project.spv
spirv-val --target-env vulkan1.3 build/optimized/muse_norm_scalar_project.spv
