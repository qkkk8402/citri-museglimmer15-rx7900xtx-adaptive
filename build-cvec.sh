#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
source portable-env.sh
mkdir -p build/optimized work/tmp
export TMPDIR="$PWD/work/tmp"
# The engine's CITRI_CVEC shaders use a different opcode 43 and push layout.
# Build the CLI variants from the pristine, pinned sources instead.
src=build/engine/shaders
mkdir -p build/project-src
tar -xzf build/engine-pr2.tar.gz -C build/project-src --strip-components=2 --wildcards \
    '*/shaders/decode.comp' '*/shaders/muse_norm_scalar.comp'
base=build/project-src
grep -q 'switch(OPCODE) {' "$base/decode.comp"
sed '/switch(OPCODE) {/r project.glsl' "$base/decode.comp" > build/project.comp
for suffix in '' _prompt; do
    out="build/optimized/project$suffix.spv"
    glslc -I"$src" --target-env=vulkan1.3 -DMUSE ${suffix:+-DPROMPT} -O -DSUBGROUP_SUM build/project.comp -o "$out"
    spirv-val --target-env vulkan1.3 "$out"
done
cp "$base/muse_norm_scalar.comp" build/norm_scalar.comp
patch -d build --batch --fuzz=0 -p1 < cvec-norm.patch
glslc -I"$src" --target-env=vulkan1.3 -O build/norm_scalar.comp -o build/optimized/muse_norm_scalar_project.spv
spirv-val --target-env vulkan1.3 build/optimized/muse_norm_scalar_project.spv
