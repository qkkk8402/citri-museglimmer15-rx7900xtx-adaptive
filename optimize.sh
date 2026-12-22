#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
source portable-env.sh
mkdir -p build/adaptive build/optimized
cp -a build/engine/lib build/adaptive/
ln -sfn ../engine/build build/adaptive/build
ln -sfn ../engine/deps build/adaptive/deps
patch -d build/adaptive --batch --fuzz=0 -p1 < adaptive.patch
src="$PWD/build/engine/shaders"
for width in 2 4 8; do
    variant=uniform
    if [[ $width == 8 ]]; then variant=stride; fi
    cp "$src/muse_verify_rows.comp" build/verify.comp
    patch -d build --batch --fuzz=0 -p1 < "$variant.patch"
    for suffix in '' _swiglu; do
        file="build/optimized/muse_verify_rows${suffix}$width.spv"
        glslc -I"$src" --target-env=vulkan1.3 -O -DTOKENS="$width" ${suffix:+-DSWIGLU} build/verify.comp -o "$file"
        spirv-val --target-env vulkan1.3 "$file"
    done
done
bash build-cvec.sh
