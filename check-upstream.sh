#!/usr/bin/env bash
# Exercise the real patch series and the engine/core compatibility check in isolation.
set -euo pipefail
cd "$(dirname "$0")"
root=$PWD
source scripts/engine-patches.sh
source scripts/portable-env.sh

usage() {
    cat <<'EOF'
Usage: ./check-upstream.sh [--latest] [--update-lock] [engine-commit [core-commit]]

Verify patches and core/engine compatibility against candidate upstream commits.

  --latest       Resolve latest HEAD commits from GitHub via git ls-remote
  --update-lock  Write verified commits and SHA-256 digests to engine.lock and core.lock
  -h, --help     Show this help

Without options or commits, checks the revisions currently pinned in engine.lock and core.lock.
EOF
}

latest=0
update_lock=0
positional=()
while (( $# )); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --latest) latest=1 ;;
        --update-lock) update_lock=1 ;;
        -*) printf 'Unknown option %s. See ./check-upstream.sh --help.\n' "$1" >&2; exit 2 ;;
        *) positional+=("$1") ;;
    esac
    shift
done

read -r pinned checksum <engine.lock
read -r core_pinned core_checksum <core.lock

if (( latest )); then
    if (( ${#positional[@]} > 0 )); then
        echo '--latest cannot be combined with explicit commit SHAs.' >&2
        exit 2
    fi
    revision=$(git ls-remote https://github.com/kazuho/citri-museglimmer15-rx7900xtx HEAD | cut -f1)
    core=$(git ls-remote https://github.com/kazuho/citri HEAD | cut -f1)
    if [[ -z $revision || -z $core ]]; then
        echo 'Failed to resolve latest upstream commits via git ls-remote.' >&2
        exit 1
    fi
else
    if (( ${#positional[@]} > 2 )); then
        usage >&2
        exit 2
    fi
    revision=${positional[0]:-$pinned}
    core=${positional[1]:-$core_pinned}
fi

if [[ ! $revision =~ ^[0-9a-f]{40}$ || ! $core =~ ^[0-9a-f]{40}$ ]]; then
    echo 'Commit arguments must be 40-character hex SHAs.' >&2
    exit 2
fi

mkdir -p work build
tmp=$(mktemp -d work/check.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT

show_upstream_commits() {
    local repo=$1 from=$2 to=$3
    [[ $from == "$to" ]] && return 0
    echo "=== Upstream $repo commits (${from:0:7}..${to:0:7}) ==="
    local payload
    if payload=$(curl --proto '=https' -fsSL --max-time 10 \
        -H 'Accept: application/vnd.github+json' \
        "https://api.github.com/repos/kazuho/$repo/compare/$from...$to" 2>/dev/null); then
        ruby3.3 --disable-gems -rjson -e '
          data = JSON.parse(STDIN.read)
          commits = data["commits"] || []
          if commits.empty?
            puts "  (no commits ahead; status=#{data["status"]})"
          else
            commits.each { |c| puts "  #{c["sha"][0, 7]} #{c.dig("commit", "message").to_s.lines.first.to_s.chomp}" }
          end
        ' <<< "$payload" || true
    else
        echo "  (commit list unavailable offline or rate-limited)"
    fi
}

show_upstream_commits citri-museglimmer15-rx7900xtx "$pinned" "$revision"
show_upstream_commits citri "$core_pinned" "$core"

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
    printf '%s %s\n' "$rev" "$digest" > "$tmp/$name.lock"
    echo "$name.lock  $rev $digest" >> "$tmp/pins"
}

candidate citri-museglimmer15-rx7900xtx engine "$revision" "$pinned" "$checksum"
candidate citri core "$core" "$core_pinned" "$core_checksum"
check_core "$tmp/engine" "$tmp/core/lib"
apply_patch_file "$tmp/core/lib" local/session-state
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
prepare_cvec_shaders "$tmp/engine/shaders" "$tmp"
[[ -f "$tmp/engine/shaders/private_words.glsl" && -f "$tmp/engine/ext/citri/engine/museglimmer15/rx7900xtx/relax-shared-memory.rb" ]] ||
    { echo 'Missing shader helpers required by k_strips/build.sh.' >&2; exit 1; }
echo 'Patch and version checks passed. Candidate locks'
cat "$tmp/pins"

if (( update_lock )); then
    cp "$tmp/engine.lock" engine.lock
    cp "$tmp/core.lock" core.lock
    echo 'Updated engine.lock and core.lock.'
fi
