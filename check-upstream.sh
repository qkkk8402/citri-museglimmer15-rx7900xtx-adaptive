#!/usr/bin/env bash
# Exercise the real patch series and the engine/core compatibility check in isolation.
set -euo pipefail
cd "$(dirname "$0")"
root=$PWD
source scripts/engine-patches.sh
source scripts/portable-env.sh
read -r pinned checksum <engine.lock
read -r core_pinned core_checksum <core.lock
revision=${1:-$pinned}
core=${2:-$core_pinned}
if (( $# > 2 )) || [[ ! $revision =~ ^[0-9a-f]{40}$ || ! $core =~ ^[0-9a-f]{40}$ ]]; then
    echo 'Usage: ./check-upstream.sh [engine-commit [core-commit]]' >&2
    exit 2
fi
mkdir -p work build
tmp=$(mktemp -d work/check.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT

candidate() {
    local repo=$1 name=$2 rev=$3 pin=$4 expected=$5 archive digest
    archive="build/$name-$rev.tar.gz"
    if [[ ! -f $archive ]]; then
        curl --proto '=https' -fsSL --retry 3 "https://codeload.github.com/kazuho/$repo/tar.gz/$rev" -o "$tmp/download"
        mv "$tmp/download" "$archive"
    fi
    digest=$(sha256sum "$archive" | cut -d' ' -f1)
    if [[ $rev == "$pin" && $digest != "$expected" ]]; then
        echo "Checksum mismatch: $archive" >&2
        exit 1
    fi
    mkdir -p "$tmp/$name"
    tar -xzf "$archive" --strip-components=1 -C "$tmp/$name"
    echo "$name.lock  $rev $digest" >> "$tmp/pins"
}
candidate citri-museglimmer15-rx7900xtx engine "$revision" "$pinned" "$checksum"
candidate citri core "$core" "$core_pinned" "$core_checksum"
check_core "$tmp/engine" "$tmp/core/lib"
[[ -f build/llama.tar.gz ]] || { echo 'Run ./build.sh first to cache llama.cpp.' >&2; exit 1; }
mkdir -p "$tmp/engine/deps/llama.cpp"
tar -xzf build/llama.tar.gz --strip-components=1 -C "$tmp/engine/deps/llama.cpp"
# Inspect each independent PR against the unmodified candidate before applying any.
for pr in "${upstream_prs[@]}"; do
    file="$root/patches/upstream/$pr.patch"
    probe=(patch --dry-run --force --fuzz=0 -p1 -d "$tmp/engine")
    if "${probe[@]}" < "$file" >/dev/null; then
        echo "PR #$pr: applicable"
    elif "${probe[@]}" --reverse < "$file" >/dev/null; then
        echo "PR #$pr: reverse applies, check for inclusion before retiring"
    else
        echo "PR #$pr: review upstream changes and rebase if needed"
    fi
done
patch_engine "$tmp/engine"
apply_patch_file "$tmp/engine" local/iq4-engine
prepare_cvec_shaders "$tmp/engine/shaders" "$tmp"
prepare_iq4_prefill "$tmp/engine/shaders" "$tmp"
echo 'Patch and version checks passed. Candidate locks'
cat "$tmp/pins"
