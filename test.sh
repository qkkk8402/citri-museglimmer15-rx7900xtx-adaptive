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
  --cvec         Include control-vector and token-cache tests (TEST_CVEC=1)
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
bash test-router.sh
if (( router_only )); then exit 0; fi
[[ -x sysroot/usr/bin/ruby3.3 && -d build/adaptive/lib ]] ||
    { echo 'Run ./build.sh before running engine tests.' >&2; exit 1; }
source portable-env.sh
mkdir -p work/tmp
export TMPDIR="$PWD/work/tmp" CITRI_XTX_TAILS=1 CITRI_XTX_SPV="$PWD/build/optimized"
for file in build/optimized/*.spv; do spirv-val --target-env vulkan1.3 "$file"; done
minitest=("$sysroot"/usr/lib/ruby/gems/3.3.0/gems/minitest-*/lib)
for mode in engine adaptive; do
    args=(ruby3.3 --disable-gems -Ibuild/"$mode"/lib -Ibuild/core -Ibuild/deps/lib -rcitri/engine/museglimmer15/rx7900xtx -r./xtx)
    if [[ ${TEST_CVEC:-0} == 1 ]]; then "${args[@]}" test-quant.rb; fi
    "${args[@]}" -I"${minitest[0]}" test-vision.rb
    "${args[@]}" test-backports.rb
    CITRI_RETUNE_VERIFY=0 CITRI_REUSE_ZEROES=0 "${args[@]}" test-backports.rb
    if [[ $mode == adaptive ]]; then
        "${args[@]}" test-adaptive.rb
        CITRI_XTX_GROUP_LAYERS=4 "${args[@]}" test-adaptive.rb
        "${args[@]}" test-tails.rb
        TARGET_QUANT=IQ4_XS CITRI_IQ4_PREFILL=1 "${args[@]}" test-tails.rb
        "${args[@]}" -I"${minitest[0]}" test-tree.rb
        "${args[@]}" test-greedy.rb
        if [[ ${TEST_CVEC:-0} == 1 ]]; then
            CITRI_IQ4_ROWS16=1 "${args[@]}" test-rows16.rb
            CITRI_GATE_BESIDE=1 CITRI_IQ4_PREFILL=1 "${args[@]}" test-prefill.rb
            CITRI_GATE_BESIDE=0 CITRI_IQ4_PREFILL=1 "${args[@]}" test-prefill.rb
            CITRI_VERIFY_OPT=0 CITRI_CU_TILE64=0 CITRI_XTX_TAILS=0 "${args[@]}" test-prefill.rb
            CITRI_IQ4_ROWS16=1 "${args[@]}" test-quant.rb
            "${args[@]}" test-cvec.rb
            "${args[@]}" test-token-cache.rb 2> "$TMPDIR/token-cache.log" || { tail -20 "$TMPDIR/token-cache.log" >&2; exit 1; }
        fi
    fi
done
ruby3.3 --disable-gems -Ibuild/engine/lib -Ibuild/core -Ibuild/deps/lib -I"${minitest[0]}" -e 'Dir["build/engine/test/*_test.rb"].each { |f| require_relative f }'
