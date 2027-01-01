# Shared by the build, serve.sh (--opt), and the isolated upstream compatibility check.
apply_patch_file() {
    local dir=$1 name=$2 file="$root/patches/$2.patch"
    echo "Applying $name.patch"
    # Remove files created by this patch so repeated ./build.sh runs are idempotent.
    awk '
        /^\+\+\+ / { path=$0; sub(/^\+\+\+ [^\/]+\//, "", path); sub(/\t.*$/, "", path); next }
        path != "" && /^@@ -0,0 / { print path; path=""; next }
        { path="" }
    ' "$file" |
    while IFS= read -r created; do
        [[ -n $created && $created != /* && $created != *..* ]] && rm -f "$dir/$created"
    done
    patch -d "$dir" --forward --batch --fuzz=0 -p1 < "$file"
}

upstream_prs=(46 51 52 53)

# Local stems are applied below. upstream/<PR> is applied via upstream_prs.
# Format: "opt-name:source:ENV_VAR:description"
local_opt_patches=(
    "context-ngram:upstream/46:CITRI_CONTEXT_NGRAM:Compare estimated copy and DFlash2 speeds for repeated text (target verified, rounding may change output)"
)

patch_engine() {
    local pr
    for pr in "${upstream_prs[@]}"; do
        apply_patch_file "$1" "upstream/$pr"
    done
    local name
    for name in profile-extras portable-shaderc dflash-stats gguf-read mapped-strips; do
        apply_patch_file "$1" "local/$name"
    done
    local entry opt stem env_var desc
    for entry in "${local_opt_patches[@]}"; do
        IFS=: read -r opt stem env_var desc <<< "$entry"
        [[ $stem == upstream/* ]] && continue
        apply_patch_file "$1" "local/$stem"
    done
}

prepare_cvec_shaders() {
    grep -q 'switch(OPCODE) {' "$1/decode.comp" || { echo 'Missing project.glsl insertion point' >&2; return 1; }
    sed "/switch(OPCODE) {/r $root/patches/local/project.glsl" "$1/decode.comp" > "$2/project.comp"
    cp "$1/muse_norm_scalar.comp" "$2/norm_scalar.comp"
    apply_patch_file "$2" local/cvec-norm
}

# Read the gemspec as text. Never execute a candidate's Ruby during inspection.
check_core() {
    ruby3.3 --disable-gems -rrubygems/requirement -e '
      spec = File.read(Dir[ARGV[0] + "/*.gemspec"].fetch(0))
      line = spec.lines.find { |l| l.match?(/add_dependency\s+["\x27]citri["\x27]/) } or abort "Missing citri dependency"
      requirement = Gem::Requirement.new(*line.scan(/["\x27]([^"\x27]+)["\x27]/).flatten.drop(1))
      version = File.read(ARGV[1] + "/citri/version.rb")[/VERSION\s*=\s*["\x27]([\d.]+)/, 1] or abort "Missing core version"
      abort "citri #{version} does not satisfy #{requirement}" unless requirement.satisfied_by?(Gem::Version.new(version))
      puts "citri #{version} satisfies #{requirement}"
    ' "$1" "$2"
}
