#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p work/tmp packages sysroot
export TMPDIR="$PWD/work/tmp"
if [[ $(dpkg --print-architecture) != amd64 ]]; then echo 'Expected Ubuntu amd64' >&2; exit 1; fi
if [[ ${OFFLINE:-0} != 1 ]]; then
    (cd packages && apt-get download glslc libruby3.3 libshaderc-dev libshaderc1 libvulkan-dev libyaml-0-2 ruby3.3-dev ruby3.3 spirv-headers spirv-tools)
fi
for pkg in packages/*.deb; do dpkg-deb -x "$pkg" sysroot; done
bash fetch-pr2.sh
bash compile-pr2.sh
bash optimize.sh
