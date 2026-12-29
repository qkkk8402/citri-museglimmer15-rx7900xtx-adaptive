require 'open3'

# Attach the same identity to buffered replies and to each SSE frame that
# carries the completion envelope. Citri core still owns serialization.
module AdaptiveEngineIdentity
  def self.read(root)
    engine_spec = File.join(root, 'build/engine/citri-museglimmer15-rx7900xtx.gemspec')
    engine_pin = File.join(root, 'build/engine.revision')
    version = File.read(engine_spec)[/^\s*s\.version\s*=\s*['"]([^'"]+)['"]/, 1] if File.file?(engine_spec)
    revision = File.read(engine_pin)[/\A[0-9a-f]{40}(?=\s|\z)/] if File.file?(engine_pin)
    {
      engine: version ? "citri/#{version}" : 'citri',
      engine_version: version,
      engine_revision: revision,
      adaptive_revision: checkout_revision(root),
    }.compact.freeze
  end

  def self.checkout_revision(root)
    return unless File.exist?(File.join(root, '.git'))

    revision, status = Open3.capture2(
      'git', '--no-optional-locks', '-C', root, 'describe', '--always',
      '--dirty', '--abbrev=12', '--exclude=*', err: File::NULL
    )
    revision.strip if status.success?
  rescue Errno::ENOENT
    nil
  end
  private_class_method :checkout_revision

  IDENTITY = read(File.expand_path('..', __dir__))
  private_constant :IDENTITY

  def properties = super.merge(IDENTITY)

  private

  def complete_response(base, ...) = super(base.merge(IDENTITY), ...)
  def stream_response(base, ...) = super(base.merge(IDENTITY), ...)
end
