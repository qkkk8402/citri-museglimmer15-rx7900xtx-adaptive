require 'time'
require_relative 'request_stats'

module AdaptiveDFlashStats
  # One collector per completion. In particular, a suspended decode and
  # a short request served between its rounds must never share counters.
  class Counters
    attr_writer :elapsed

    def initialize
      @rounds = @anchor_only = 0
      @widths = Hash.new(0)
      @sources = %i[dflash2 context_ngram].to_h do |source|
        [source, {rounds: 0, proposed: 0, accepted: 0, accepted_histogram: Array.new(16, 0)}]
      end
      @sources[:context_ngram].update(matches: 0, deferred: 0)
    end

    def record(source, proposed, accepted, matched)
      @rounds += 1
      @widths[proposed > 7 ? 16 : proposed + 1] += 1
      return @anchor_only += 1 unless source

      if matched
        history = @sources[:context_ngram]
        history[:matches] += 1
        history[:deferred] += 1 if source == :dflash2
      end
      counts = @sources.fetch(source)
      counts[:rounds] += 1
      counts[:proposed] += proposed
      counts[:accepted] += accepted
      counts[:accepted_histogram][accepted] += 1
    end

    def summary
      return unless @elapsed

      @sources.merge(rounds: @rounds, anchor_only: @anchor_only, verify_widths: @widths,
                     draft_ms: @elapsed[:draft]*1000, verify_ms: @elapsed[:verify_run]*1000)
    end
  end

  module RequestTimings
    attr_accessor :dflash_stats, :speculative

    def to_h
      speculative ? super.merge(speculative: speculative) : super
    end
  end

  def self.install(engine, env = ENV)
    response = env['CITRI_DFLASH_STATS'] == '1'
    path = env['CITRI_DFLASH_STATS_LOG']
    detailed = env['CITRI_CACHE_STATS'] == '1'
    raise ArgumentError, 'extended statistics require a log file' if detailed && path.to_s.empty?
    return if !response && path.to_s.empty?

    engine.extend(self)
    engine.configure_stats(response, path, detailed)
  end

  def configure_stats(response, path, detailed)
    @stats_response = response
    return if path.to_s.empty?

    @stats_log = File.open(path, 'a', 0600)
    @stats_log.sync = true
    if detailed
      @stats_instance = SecureRandom.uuid
      extend AdaptiveRequestStats::Preparation
      @images&.extend(AdaptiveRequestStats::ImageTiming)
      if @cache
        @cache.extend(AdaptiveRequestStats::Cache)
        @cache.slot_logger = ->(event) { log_slot(path, event) }
      end
    end
  end

  def close
    super
  ensure
    @stats_log&.close
  end

  private

  def complete(prepared, request, limit, timings, &emit)
    if @stats_instance && (trace = AdaptiveRequestStats.current)
      trace.begin_request(prepared, request, limit, context_size, @message_start)
      timings.extend(AdaptiveRequestStats::Timings)
      timings.request_trace = trace
    end
    timings.extend(RequestTimings)
    timings.dflash_stats = Counters.new
    result = super
    # Only expose the summary after generation, even with timings_per_token.
    timings.speculative = timings.dflash_stats.summary
    timings.speculative[:sampling] = request.sampling if timings.speculative
    result
  end

  # Wrap the final result outside Citri's generation lock. Do not register
  # a progress observer or write from the token emission callback.
  def with_stats_log(base, generate)
    return generate unless @stats_log

    proc do |&emit|
      trace = AdaptiveRequestStats::Trace.new(base[:id]) if @stats_instance
      begin
        result = if trace
                   AdaptiveRequestStats.collect(trace) { generate.call(&emit) }
                 else
                   generate.call(&emit)
                 end
      rescue StandardError => e
        log_stats(base, e.is_a?(Citri::Cancelled) ? 'disconnect' : 'error', nil, trace) if trace
        raise
      end
      reason, _, timings = result
      log_stats(base, reason, timings, trace)
      timings.delete(:speculative) unless @stats_response
      result
    end
  end

  # A save can be the final operation before shutdown. Keep the request
  # stream compatible with readers expecting one completion per line.
  def log_slot(path, event)
    row = event.merge(instance_id: @stats_instance, timestamp: Time.now.utc.iso8601(3))
    File.open("#{path}.slots.jsonl", 'a', 0600) { |file| file.puts(JSON.generate(row)) }
  rescue SystemCallError, IOError, JSON::GeneratorError => e
    warn "Slot statistics: #{e.class}"
  end

  def log_stats(base, reason, timings, trace)
    record = @adaptive_response_metadata.merge(
      timestamp: Time.now.utc.iso8601(3), id: base[:id], model: base[:model],
      quant: ENV.fetch('TARGET_QUANT', 'Q4_K_XL'), finish_reason: reason, timings: timings
    )
    record.update(trace.finish, schema: 2, instance_id: @stats_instance) if trace
    record[:startup_ms] = @startup_ms if trace && @startup_ms
    @stats_log.write(JSON.generate(record) << "\n")
  rescue SystemCallError, IOError, JSON::GeneratorError => e
    warn "DFlash statistics: #{e.message}"
  end

  def complete_response(base, chat, generate)
    super(base, chat, with_stats_log(base, generate))
  end

  def stream_response(env, base, chat, usage, live, generate, progress, report)
    super(env, base, chat, usage, live, with_stats_log(base, generate), progress, report)
  end
end
