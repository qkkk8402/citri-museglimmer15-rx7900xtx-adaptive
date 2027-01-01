#!/usr/bin/env bash
# Keep the server gems and both source trees inside this checkout.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
source scripts/portable-env.sh
mkdir -p build
cd build
fetch() {
    local url=$1 file=$2 sha=$3
    if [[ ! -f $file ]]; then
        curl --proto '=https' -fsSL --retry 3 "$url" -o "$file.part"
        printf '%s  %s.part\n' "$sha" "$file" | sha256sum -c -
        mv "$file.part" "$file"
    else
        printf '%s  %s\n' "$sha" "$file" | sha256sum -c -
    fi
}
source "$root/scripts/engine-patches.sh"
read -r revision checksum < "$root/engine.lock"
archive="engine-$revision.tar.gz"
fetch "https://codeload.github.com/kazuho/citri-museglimmer15-rx7900xtx/tar.gz/$revision" "$archive" "$checksum"
fetch https://codeload.github.com/kazuho/llama.cpp/tar.gz/385e30ae52aa22bfaa56e6f10773e60801e3027b llama.tar.gz 8997b9b433fe93a4dfa65e624a27a0d29bb6ab188dbafb448d13def2fe59a323
read -r core_revision core_checksum < "$root/core.lock"
fetch "https://codeload.github.com/kazuho/citri/tar.gz/$core_revision" "core-$core_revision.tar.gz" "$core_checksum"
# Avoid carrying removed files or old compiled objects across revisions.
if [[ ! -f engine.revision || $(<engine.revision) != "$revision" ]]; then
    rm -rf engine optimized
fi
if [[ ! -f core.revision || $(<core.revision) != "$core_revision" ]]; then
    rm -rf core
fi
mkdir -p engine/deps/llama.cpp core deps
tar -xzf "$archive" --strip-components=1 -C engine
tar -xzf llama.tar.gz --strip-components=1 -C engine/deps/llama.cpp
tar -xzf "core-$core_revision.tar.gz" --strip-components=2 -C core --wildcards '*/lib/*'
gem_lib() {
    fetch "https://rubygems.org/gems/$1.gem" "$1.gem" "$2"
    tar -xOf "$1.gem" data.tar.gz | tar -xzf - -C deps lib
}
gem_lib rack-3.2.9 8235c1d08f0c461bedcff4413bbeba888173e5b09e1332ae951c98f0ee460dcc
gem_lib rackup-2.3.1 6c79c26753778e90983761d677a48937ee3192b3ffef6bc963c0950f94688868
gem_lib webrick-1.9.2 beb4a15fc474defed24a3bda4ffd88a490d517c9e4e6118c3edce59e45864131
echo "$core_revision" >core.revision
check_core engine core
apply_patch_file core local/session-state
patch_engine engine
echo "$revision" > engine.revision
