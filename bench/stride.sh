#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/portable-env.sh
src=build/engine/shaders
mkdir -p build/bench
# Keep all eight scale/min pairs. Only pad the shared activation rows.
sed -e 's/staged_x\[TOKENS\*32\*10\]/staged_x[TOKENS*32*11]/' \
    -e 's/staged_x\[pair\*10+j\]/staged_x[pair*11+j]/g' \
    -e 's/uint q=(t\*32+lane)\*10;/uint q=(t*32+lane)*11;/g' \
    "$src/muse_verify_rows.comp" > build/bench/verify.comp
[[ $(grep -c '\*11' build/bench/verify.comp) == 5 ]]
for suffix in '' _swiglu; do
    file="build/bench/muse_verify_rows${suffix}8.spv"
    glslc -I"$src" --target-env=vulkan1.3 -O -DTOKENS=8 ${suffix:+-DSWIGLU} build/bench/verify.comp -o "$file"
    spirv-val --target-env vulkan1.3 "$file"
done
