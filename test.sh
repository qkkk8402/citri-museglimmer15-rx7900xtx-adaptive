#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
bash test-router.sh
source portable-env.sh
export TMPDIR="$PWD/work/tmp" CITRI_XTX_TAILS=1 CITRI_XTX_SPV="$PWD/build/optimized"
for file in build/optimized/*.spv; do spirv-val --target-env vulkan1.3 "$file"; done
minitest=("$sysroot"/usr/lib/ruby/gems/3.3.0/gems/minitest-*/lib)
for mode in engine adaptive; do
    args=(ruby3.3 --disable-gems -Ibuild/"$mode"/lib -Ibuild/core -Ibuild/deps/lib -rcitri/engine/museglimmer15/rx7900xtx -r./xtx)
    "${args[@]}" test-tails.rb
    "${args[@]}" -I"${minitest[0]}" test-vision.rb
    if [[ $mode == adaptive ]]; then
        "${args[@]}" test-adaptive.rb
        "${args[@]}" test-greedy.rb
        "${args[@]}" test-prefix.rb
        if [[ ${TEST_CVEC:-0} == 1 ]]; then
            "${args[@]}" test-cvec.rb
            "${args[@]}" test-token-cache.rb 2> "$TMPDIR/token-cache.log" || { tail -20 "$TMPDIR/token-cache.log" >&2; exit 1; }
        fi
    fi
done
ruby3.3 --disable-gems -Ibuild/engine/lib -Ibuild/core -Ibuild/deps/lib -I"${minitest[0]}" -e 'Dir["build/engine/test/*_test.rb"].each { |f| require_relative f }'
