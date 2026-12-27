#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
root=$PWD
source engine-patches.sh
source portable-env.sh
mkdir -p build/adaptive build/optimized
cp -a build/engine/lib build/adaptive/
ln -sfn ../engine/build build/adaptive/build
ln -sfn ../engine/deps build/adaptive/deps
apply_patch_file build/adaptive local/iq4-engine
src="$PWD/build/engine/shaders"
# Mixed Q4_K scales need the upstream decoder, including all four metadata words.
for suffix in '' _swiglu; do
    file="build/optimized/muse_verify_rows${suffix}16.spv"
    glslc -I"$src" --target-env=vulkan1.3 -O -DTOKENS=16 -DROWS=1 -DWAVES=8 \
        ${suffix:+-DSWIGLU} "$src/muse_verify_rows.comp" -o "$file"
    spirv-val --target-env vulkan1.3 "$file"
done
bash build-cvec.sh

prepare_iq4_prefill "$src" build
for tokens in 128 192; do
    for suffix in '' _swiglu; do
        file="build/optimized/iq4_prefill_${tokens}$suffix.spv"
        glslc -I"$src" --target-env=vulkan1.3 -O -DTOKENS="$tokens" ${suffix:+-DSWIGLU} \
            build/muse_matrix_f16.comp -o "$file"
        spirv-val --target-env vulkan1.3 "$file"
    done
done
bash build-upstream-shaders.sh
