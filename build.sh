#!/usr/bin/env bash
set -euo pipefail
while (( $# )); do
    case "$1" in
        -h|--help)
            cat <<'EOF'
Usage: ./build.sh [--jobs N] [--skip-package-download]

Build Citri and compile its Vulkan shaders for Ubuntu amd64.

  --jobs N                 Parallel build jobs (JOBS, default 6)
  --skip-package-download  Reuse packages/*.deb (OFFLINE=1)
  -h, --help               Show this help

Engine and library archives are fetched if missing from build/.
EOF
            exit 0
            ;;
        --jobs)
            if [[ ! ${2:-} =~ ^[1-9][0-9]*$ ]]; then
                echo '--jobs requires a positive integer.' >&2
                exit 2
            fi
            export JOBS=$2
            shift
            ;;
        --skip-package-download) export OFFLINE=1 ;;
        *) printf 'Unknown option %s. See ./build.sh --help.\n' "$1" >&2; exit 2 ;;
    esac
    shift
done
cd "$(dirname "$0")"
mkdir -p work/tmp packages sysroot
export TMPDIR="$PWD/work/tmp"
if [[ $(dpkg --print-architecture) != amd64 ]]; then echo 'Expected Ubuntu amd64' >&2; exit 1; fi
if [[ ${OFFLINE:-0} != 1 ]]; then
    (cd packages && apt-get download glslc libruby3.3 libshaderc-dev libshaderc1 libvulkan-dev libyaml-0-2 ruby3.3-dev ruby3.3 spirv-headers spirv-tools)
fi
shopt -s nullglob
packages=(packages/*.deb)
if (( ${#packages[@]} == 0 )); then
    echo 'No .deb files in packages/. Run ./build.sh to download them.' >&2
    exit 1
fi
for pkg in "${packages[@]}"; do dpkg-deb -x "$pkg" sysroot; done
bash scripts/fetch.sh
bash scripts/compile.sh
bash scripts/build-cvec.sh
bash k_strips/build.sh
