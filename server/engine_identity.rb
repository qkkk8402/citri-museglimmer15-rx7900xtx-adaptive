require 'open3'
require_relative 'engine_options'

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

  def initialize(cvec_settings: nil, response_info: 'standard', **kwargs)
    raise ArgumentError, 'invalid response_info' unless %w[minimal standard full].include?(response_info)
    @response_info = response_info
    @adaptive_cvec_settings = cvec_settings
    options = AdaptiveEngineOptions.snapshot(cvec_enabled: !cvec_settings.nil?)
    super(**kwargs)
    @adaptive_response_metadata = IDENTITY.merge(engine_options: options.merge(parallel: parallel).freeze).freeze
  end

  def properties
    properties = super.merge(@adaptive_response_metadata, engine_settings: engine_settings)
    properties[:cvec] = @adaptive_cvec_settings if @adaptive_cvec_settings
    properties
  end

  private

  def engine_settings
    {
      response_info: @response_info, context_size: context_size, parallel: parallel, cvec: @adaptive_cvec_settings,
      dflash_stats: !!@stats_response, stats_log: @stats_instance ? 'detailed' : (@stats_log ? 'dflash' : 'off')
    }.compact
  end

  def generation_settings(prepared, request, limit)
    settings = {max_tokens: limit, cache_prompt: request.reuse, seed: request.seed}
    if prepared.respond_to?(:sampling) && prepared.sampling
      settings[:sampling] = AdaptiveEngineOptions.sampling(prepared.sampling)
    end
    if request.chat
      data = request.data
      effort = data['reasoning_effort'] || data.fetch('chat_template_kwargs', {})['reasoning_effort'] ||
               @template_kwargs&.fetch('reasoning_effort', nil)
      settings[:reasoning_effort] = effort if %w[low medium high xhigh].include?(effort)
    end
    settings
  end

  def complete(prepared, request, limit, timings, &emit)
    return super unless @response_info == 'full'

    settings = Thread.current[:citri_response_settings]
    settings[:generation_settings] = generation_settings(prepared, request, limit) if settings
    super
  end

  # The core builds its request and clips the limit before calling complete.
  # Bind the output to this invocation of generate, including deferred SSE bodies.
  # Only add it to the envelope after all token events have been serialized.
  def with_settings(base, generate)
    return generate unless @response_info == 'full'

    proc do |&emit|
      previous = Thread.current[:citri_response_settings]
      settings = Thread.current[:citri_response_settings] = {}
      result = generate.call(&emit)
      base.update(settings, engine_settings: engine_settings)
      result
    ensure
      Thread.current[:citri_response_settings] = previous
    end
  end

  def complete_response(base, chat, generate)
    return super if @response_info == 'minimal'

    envelope = base.merge(@adaptive_response_metadata)
    super(envelope, chat, with_settings(envelope, generate))
  end

  def stream_response(env, base, chat, usage, live, generate, progress, report)
    return super if @response_info == 'minimal'

    envelope = base.merge(@adaptive_response_metadata)
    super(env, envelope, chat, usage, live, with_settings(envelope, generate), progress, report)
  end
end
