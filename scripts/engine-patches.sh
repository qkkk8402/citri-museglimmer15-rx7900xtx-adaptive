# Shared by the build and the isolated upstream compatibility check.
apply_patch_file() {
    echo "Applying $2.patch"
    patch -d "$1" --forward --batch --fuzz=0 -p1 < "$root/patches/$2.patch"
}

upstream_prs=(13)

patch_engine() {
    local pr
    for pr in "${upstream_prs[@]}"; do
        apply_patch_file "$1" "upstream/$pr"
    done
    local name
    # Remove patch-created shader files before reapplying over an existing build tree.
    rm -f "$1/shaders/muse_pack_q16.comp" "$1/shaders/muse_prompt_attention_full64.comp"
    for name in profile-extras portable-shaderc penalty-tree full-attention-k64; do
        apply_patch_file "$1" "local/$name"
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
