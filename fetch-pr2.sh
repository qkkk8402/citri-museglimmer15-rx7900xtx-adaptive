#!/usr/bin/env bash
# Keep the server gems and both source trees inside this checkout.
set -euo pipefail
cd "$(dirname "$0")"
root=$PWD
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
fetch https://codeload.github.com/kazuho/citri-museglimmer15-rx7900xtx/tar.gz/5120a60d757682c17004b65714047e1b176a1c62 engine-pr2.tar.gz 00d35483215ba6c98bf615e47aa89dd2f0c47097ecdeaa22692d5786da9c74cc
fetch https://codeload.github.com/kazuho/llama.cpp/tar.gz/385e30ae52aa22bfaa56e6f10773e60801e3027b llama.tar.gz 8997b9b433fe93a4dfa65e624a27a0d29bb6ab188dbafb448d13def2fe59a323
fetch https://codeload.github.com/kazuho/citri/tar.gz/1d173e9e1e47577c7782370d8f8edb7be8b0e36a core-pr1.tar.gz fd8531825a47fd7b95051a65433bbb066abe544c9e4a57adb0f3325d86f99764
mkdir -p engine/deps/llama.cpp core deps
tar -xzf engine-pr2.tar.gz --strip-components=1 -C engine
tar -xzf llama.tar.gz --strip-components=1 -C engine/deps/llama.cpp
tar -xzf core-pr1.tar.gz --strip-components=2 -C core --wildcards '*/lib/*'
gem_lib() {
    fetch "https://rubygems.org/gems/$1.gem" "$1.gem" "$2"
    tar -xOf "$1.gem" data.tar.gz | tar -xzf - -C deps lib
}
gem_lib rack-3.2.9 8235c1d08f0c461bedcff4413bbeba888173e5b09e1332ae951c98f0ee460dcc
gem_lib rackup-2.3.1 6c79c26753778e90983761d677a48937ee3192b3ffef6bc963c0950f94688868
gem_lib webrick-1.9.2 beb4a15fc474defed24a3bda4ffd88a490d517c9e4e6118c3edce59e45864131
cd engine
for file in unsloth tails; do patch --batch --fuzz=0 -p1 < "$root/$file.patch"; done
patch --batch --fuzz=0 -p1 < "$root/portable-shaderc.patch"
patch --batch --fuzz=0 -p1 < "$root/cvec.patch"
