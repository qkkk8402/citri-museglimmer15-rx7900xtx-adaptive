#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source portable-env.sh
bash bench/stride.sh
export CITRI_XTX_SPV="$PWD/build/optimized" CITRI_XTX_TAILS=1 OMP_NUM_THREADS=4
for quant in IQ4_XS Q4_K_XL; do
    routes=(normal stride)
    if [[ $quant == Q4_K_XL ]]; then routes=(normal); fi
    for route in "${routes[@]}"; do
        TARGET_QUANT=$quant BENCH_ROUTE=$route ruby3.3 --disable-gems \
          -Ibuild/adaptive/lib -Ibuild/core -Ibuild/deps/lib bench/check.rb
    done
done
