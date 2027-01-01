#!/usr/bin/env bash
set -euo pipefail
router_only=0
cvec=0
for arg in "$@"; do
    case "$arg" in
        -h|--help)
            cat <<'EOF'
Usage: ./test.sh [--router-only | --cvec]

Validate the router launcher, shaders and built engine.

  --router-only  Run launcher tests without a build, models or GPU
  --cvec         Include control-vector tests (TEST_CVEC=1)
  -h, --help     Show this help
EOF
            exit 0
            ;;
        --router-only) router_only=1 ;;
        --cvec) cvec=1 ;;
        *) printf 'Unknown option %s. See ./test.sh --help.\n' "$arg" >&2; exit 2 ;;
    esac
done
if (( router_only && cvec )); then
    echo '--router-only and --cvec cannot be combined.' >&2
    exit 2
fi
if (( cvec )); then export TEST_CVEC=1; fi
cd "$(dirname "$0")"
bash test/router.sh
if (( router_only )); then exit 0; fi
[[ -x sysroot/usr/bin/ruby3.3 && -d build/engine/lib ]] ||
    { echo 'Run ./build.sh before running engine tests.' >&2; exit 1; }
source scripts/portable-env.sh
mkdir -p work/tmp
export TMPDIR="$PWD/work/tmp"
for file in build/optimized/*.spv; do spirv-val --target-env vulkan1.3 "$file"; done
minitest=("$sysroot"/usr/lib/ruby/gems/3.3.0/gems/minitest-*/lib)
args=(ruby3.3 --disable-gems -Ibuild/engine/lib -Ibuild/core -Ibuild/deps/lib -rcitri/engine/museglimmer15/rx7900xtx -r./server/xtx)
ruby3.3 --disable-gems -Ibuild/core -Ibuild/deps/lib -I"${minitest[0]}" test/engine_identity.rb
ruby3.3 --disable-gems -Ibuild/core -Ibuild/deps/lib -I"${minitest[0]}" test/request_stats.rb
ruby3.3 --disable-gems -Ibuild/core -I"${minitest[0]}" test/session_state.rb
ruby3.3 --disable-gems -Ibuild/core -I"${minitest[0]}" test/slot_save.rb
"${args[@]}" test/mapped_strips.rb
ruby3.3 --disable-gems -I"${minitest[0]}" test/checkpoints.rb
ruby3.3 --disable-gems -Ibuild/engine/lib test/gguf_read.rb
"${args[@]}" -I"${minitest[0]}" test/vision.rb
"${args[@]}" -I"${minitest[0]}" test/dflash_stats.rb
"${args[@]}" test/adaptive.rb
"${args[@]}" test/tails.rb
"${args[@]}" k_strips/test.rb
if [[ ${TEST_CVEC:-0} == 1 ]]; then
    "${args[@]}" test/quant.rb
    "${args[@]}" test/prefill.rb
    "${args[@]}" test/cvec.rb
fi
ruby3.3 --disable-gems -Ibuild/engine/lib -Ibuild/core -Ibuild/deps/lib -I"${minitest[0]}" -e 'Dir["build/engine/test/*_test.rb"].each { |f| require_relative f }'
