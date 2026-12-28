#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/portable-env.sh
cd build/engine
cmake -S ext/citri/engine/museglimmer15/rx7900xtx -B build/citri-native \
    -DCMAKE_BUILD_TYPE=Release -DGGML_NATIVE=ON \
    -DRUBY_HEADER_DIR="$sysroot/usr/include/ruby-3.3.0" \
    -DRUBY_ARCH_HEADER_DIR="$sysroot/usr/include/x86_64-linux-gnu/ruby-3.3.0" \
    -DCITRI_SHADERC_ROOT="$sysroot" -DRUBY_DLEXT=so -DVulkan_INCLUDE_DIR="$sysroot/usr/include" \
    -DVulkan_LIBRARY="$(ldconfig -p | awk '/libvulkan.so.1 .*x86-64/ && !found {print $NF; found=1}')"
cmake --build build/citri-native -j "${JOBS:-6}" --target citri_museglimmer15_rx7900xtx
# Archives retain old mtimes. Rebuild these shaders even after a rollback
# from a build containing the former engine-side control vector patch.
make RUBY=ruby3.3 -W shaders/decode.comp -W shaders/muse_norm_scalar.comp -f ext/citri/engine/museglimmer15/rx7900xtx/shaders.mk -j "${JOBS:-6}" all
for shader in build/*.spv; do spirv-val --target-env vulkan1.3 "$shader"; done
ruby3.3 --disable-gems -Ilib -I../core -I../deps/lib -rrack -rrackup -rwebrick \
    -rcitri/engine/museglimmer15/rx7900xtx -e 'puts Citri::Engine::MuseGlimmer15::RX7900XTX'
