require 'securerandom'

# Server-only diagnostics. Keep only counters, monotonic times and server IDs.
# Use fixed categories, never raw text, token IDs or cache fingerprints.
module AdaptiveRequestStats
  def self.now = Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond)

  # SSE may run on a different thread from prepare. Scope the collector to
  # generate.call, which also covers synchronous GPU turns and cache selection.
  def self.current = Thread.current[:citri_request_stats]

  def self.collect(trace)
    previous = current
    Thread.current[:citri_request_stats] = trace
    yield
  ensure
    Thread.current[:citri_request_stats] = previous
  end

  class Trace
    attr_reader :id, :cache, :phase
    attr_accessor :gpu_requested

    def initialize(id)
      @id, @start = id, AdaptiveRequestStats.now
      @cache, @phase = {}, {}
    end

    def begin_request(prepared, request, limit, context_size)
      @phase[:admission_ms] = AdaptiveRequestStats.now - @start
      @prepared_at, ready = request.instance_variable_get(:@stats_prepare)
      @phase[:prepare_ms] = ready - @prepared_at if ready
      data = request.data
      messages = request.chat ? data.fetch('messages', []) : []
      @input = {
        chat: request.chat, stream: data['stream'] == true, reuse: request.reuse,
        input_n: prepared.prompt_tokens, limit: limit, context_size: context_size,
        messages: messages.size, tool_results: messages.count { |m| m['role'] == 'tool' },
        tools: data['tools'].is_a?(Array) ? data['tools'].size : 0,
        images: prepared.respond_to?(:images) ? prepared.images.size : 0
      }
      if prepared.respond_to?(:sampling) && prepared.sampling
        fields = %i[temperature reasoning_temperature top_k top_p min_p presence_penalty repetition_penalty]
        @input[:sampling] = fields.to_h { |field| [field, prepared.sampling.public_send(field)] }.compact
      end
      role = messages.last&.fetch('role', nil)
      @input[:last_role] = role if %w[user tool assistant system developer].include?(role)
      effort = data['reasoning_effort']
      @input[:reasoning_effort] = effort if %w[low medium high xhigh].include?(effort)
    end

    def prompt_finished
      return if @input[:limit].zero?

      @phase[:first_token_ms] = AdaptiveRequestStats.now - (@prepared_at || @start)
    end

    def finish
      now = AdaptiveRequestStats.now
      @phase[:generation_ms] = now - @start
      @phase[:total_ms] = now - @prepared_at if @prepared_at
      {request: @input, phases: @phase.transform_values { |v| v.round(3) }, cache: @cache}
    end
  end

  module Preparation
    private

    def prepare(request)
      started = AdaptiveRequestStats.now
      result = super
      request.instance_variable_set(:@stats_prepare, [started, AdaptiveRequestStats.now])
      result
    end
  end

  module Timings
    attr_accessor :request_trace

    def finish_prompt
      request_trace.prompt_finished
      super
    end
  end

  # Only installed on the logged engine's cache. Reuse Citri's comparisons;
  # no extra token scans, snapshots, GPU transfers or per-token callbacks.
  module Cache
    def generate(...)
      trace = AdaptiveRequestStats.current
      trace.gpu_requested = AdaptiveRequestStats.now if trace
      super
    end

    private

    def generate_session(ids, limit, sampling, seed, reuse, system_end, timings, turn, &emit)
      trace = AdaptiveRequestStats.current
      return super unless trace

      started = AdaptiveRequestStats.now
      trace.phase[:gpu_wait_ms] = started - trace.gpu_requested
      trace.cache.update(system_n: system_end, slots: resident_sessions, sessions: @sessions.size,
                         storage: @file_backed ? :file : :ram,
                         budget_bytes: @budget, used_bytes: @blocks.bytes, drops_total: @stats_drops || 0)
      if @stats_last
        trace.cache[:previous_id] = @stats_last[:id]
        trace.cache[:idle_ms] = (started - @stats_last[:ended]).round(3)
      end
      begin
        super
      ensure
        @stats_last = {id: trace.id, ended: AdaptiveRequestStats.now, system: system_end,
                       slot: @slot, used: @used} if @target
      end
    end

    def select_session(ids, boundary, reuse, copy: true)
      trace = AdaptiveRequestStats.current
      return super unless trace && copy

      c = trace.cache
      c.update(active_n: live_tokens.size, active_checkpoints: @checkpoints.size,
               best_common_n: reuse ? 0 : nil, candidates: 0)
      started = AdaptiveRequestStats.now
      position = super
      trace.phase[:select_ms] = AdaptiveRequestStats.now - started
      c[:slot] = @slot
      c[:selected_n] = position
      c[:decision] = if !reuse then 'disabled'
                     elsif position.positive? then position < c[:best_common_n] ? 'partial' : 'matched'
                     elsif c[:longest_n].to_i.zero? then 'empty'
                     elsif c[:best_common_n].zero? then 'no_common_prefix'
                     else 'no_reusable_position'
                     end
      position
    end

    def common(tokens, ids, boundary)
      n = super
      c = AdaptiveRequestStats.current&.cache
      return n unless c && c[:best_common_n] && !c.key?(:selected_n)

      c[:candidates] += 1
      c[:longest_n] = [c[:longest_n].to_i, tokens.size].max
      c[:best_common_n] = [c[:best_common_n], n].max
      if !c.key?(:active_common_n) && tokens.equal?(live_tokens)
        c[:active_common_n] = n
        if @stats_last && @stats_last[:slot] == @slot && @stats_last[:used] == @used && !@turn&.waiting
          c[:previous_prompt_common_n] = [n, @prompt_end + 1].min
          c[:previous_kv_common_n] = n
          if c[:system_n] && @stats_last[:system]
            c[:system_changed] = c[:system_n] != @stats_last[:system] || n < c[:system_n]
          end
        end
      end
      n
    end

    def resume(session, position)
      trace = AdaptiveRequestStats.current
      if trace && !trace.cache.key?(:source)
        trace.cache[:resumed] = true
      end
      super
    end

    def restore(position)
      trace = AdaptiveRequestStats.current
      return super unless trace && !trace.cache.key?(:source)

      started = AdaptiveRequestStats.now
      result = super
      trace.phase[:restore_ms] = AdaptiveRequestStats.now - started
      trace.cache[:restore_n] = position
      result
    end

    def begin_prompt
      if (trace = AdaptiveRequestStats.current)
        c = trace.cache
        c[:source] = if @cached_tokens.zero? then 'cold'
                     elsif c[:resumed] then 'session'
                     elsif c[:restore_n] then 'checkpoint'
                     else 'live'
                     end
        c[:recomputed_n] = c[:best_common_n] - @cached_tokens if c[:best_common_n]
      end
      super
    end

    def release_graph
      @stats_last = nil
      super
    end

    def drop(block)
      @stats_drops = (@stats_drops || 0) + 1
      super
    end
  end
end
