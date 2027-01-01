require 'securerandom'
require_relative 'engine_options'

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

    def begin_request(prepared, request, limit, context_size, message_start = nil)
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
      layout(prepared, message_start) if request.chat && message_start
      if prepared.respond_to?(:sampling) && prepared.sampling
        @input[:sampling] = AdaptiveEngineOptions.sampling(prepared.sampling)
      end
      role = messages.last&.fetch('role', nil)
      @input[:last_role] = role if %w[user tool assistant system developer].include?(role)
      effort = data['reasoning_effort']
      @input[:reasoning_effort] = effort if %w[low medium high xhigh].include?(effort)
    end

    # A rendered assistant reply may contain several messages. Skip marked
    # content, including literal template delimiters inside user text.
    def layout(prepared, start)
      roles = prepared.text.b.scan(/\xFF[^\xFE]*+\xFE|<\|start\|>(system|developer|assistant|user|tool)\b/n).flatten.compact
      messages, images = [], []
      vision = @input[:images].positive?
      prepared.ids.each_with_index do |id, i|
        messages << [i, roles[messages.size]] if id == start
        next unless vision && id.negative?

        if images.last && images.last[1] == i
          images.last[1] += 1
        else
          images << [i, i+1]
        end
      end
      @input[:message_starts] = messages if messages.size == roles.size
      return unless vision

      @input[:image_ranges] = images
      @cache[:images_encoded] = 0
      @phase[:image_encode_ms] = 0.0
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

  module ImageTiming
    def encode(...)
      trace = AdaptiveRequestStats.current
      return super unless trace && trace.cache.key?(:images_encoded)

      started = AdaptiveRequestStats.now
      count = super
      trace.phase[:image_encode_ms] += AdaptiveRequestStats.now - started
      trace.cache[:images_encoded] += count
      count
    end
  end

  module Turns
    def hand_over
      trace = AdaptiveRequestStats.current
      return super unless trace

      started = AdaptiveRequestStats.now
      result = super
      trace.phase[:gpu_resume_wait_ms] += AdaptiveRequestStats.now - started
      trace.cache[:gpu_handoffs] += 1
      result
    end
  end

  # Only installed on the logged engine. No extra snapshots, GPU transfers
  # or per-token callbacks.
  module Cache
    attr_accessor :slot_logger

    def self.extended(cache)
      cache.instance_variable_get(:@gpu)&.extend(Turns)
    end

    def generate(...)
      trace = AdaptiveRequestStats.current
      trace.gpu_requested = AdaptiveRequestStats.now if trace
      super
    end

    private

    # Both operations are serialized with generation by the core GPU lock.
    def write_session(path)
      measure_slot(:save) do |event|
        event[:session_id] = SecureRandom.uuid
        super(path, session_id: event[:session_id]) do |slot, prompt_end, count, positions|
          event.update(slot: slot, active_slot: @slot, prompt_end: prompt_end,
                       save_mode: respond_to?(:slot_save_mode, true) ? slot_save_mode : 'full',
                       checkpoints_saved: count, checkpoints_available: checkpoints_in(slot).size)
          if positions
            event[:available_positions] = checkpoints_in(slot).keys.sort
            event[:saved_positions] = positions
          end
          source = @stats_by_slot&.fetch(slot, nil)
          used = slot == @slot ? @used : @residents[slot].used
          event[:request_id] = source[:id] if source && source[:used] == used
        end
      end
    end

    def read_session(path)
      measure_slot(:restore) do |event|
        super do |id|
          if id.is_a?(String) && /\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/.match?(id)
            event[:session_id] = id
          end
        end
      end
    end

    def measure_slot(action)
      started = AdaptiveRequestStats.now
      event = {action: action}
      result = yield event
    ensure
      event.update(success: !!result, ms: (AdaptiveRequestStats.now - started).round(3))
      if result
        event.update(tokens: result.first, bytes: result.last)
        event[:slot_lengths] = slot_lengths
        if action == :restore
          event.update(slot: @slot, prompt_end: @prompt_end)
          @stats_restored = event
          @stats_last = nil
        end
      end
      event.delete(:session_id) unless result
      slot_logger&.call(event)
    end

    def slot_lengths
      Array.new(resident_sessions) { |i| tokens_in(i).size }
    end

    def generate_session(ids, limit, sampling, seed, reuse, system_end, timings, turn, &emit)
      trace = AdaptiveRequestStats.current
      return super unless trace

      started = AdaptiveRequestStats.now
      trace.phase[:gpu_resume_wait_ms] = 0.0
      trace.cache[:gpu_handoffs] = 0
      trace.phase[:gpu_wait_ms] = started - trace.gpu_requested
      trace.cache.update(system_n: system_end, slots: resident_sessions, sessions: @sessions.size,
                         storage: @file_backed ? :file : :ram,
                         budget_bytes: @budget, used_bytes: @blocks.bytes, drops_total: @stats_drops || 0)
      if @stats_restored
        trace.cache[:file_restore] = @stats_restored
        @stats_restored = nil
      end
      trace.cache[:checkpoint_mode] = ENV.fetch('CITRI_CHECKPOINTS', 'default')
      trace.cache[:gpu_session_bytes] = session_bytes if respond_to?(:session_bytes)
      if @stats_last
        trace.cache[:previous_id] = @stats_last[:id]
        trace.cache[:idle_ms] = (started - @stats_last[:ended]).round(3)
      end
      begin
        super
      ensure
        if @target && @request.equal?(turn)
          @stats_last = {id: trace.id, ended: AdaptiveRequestStats.now, system: system_end,
                         slot: @slot, used: @used}
          (@stats_by_slot ||= {})[@slot] = @stats_last
        end
      end
    end

    def select_session(ids, boundary, reuse, copy: true)
      trace = AdaptiveRequestStats.current
      return super unless trace && copy

      c = trace.cache
      c[:slot_lengths] = slot_lengths
      c[:active_slot] = @slot
      c[:checkpoint_positions] = @checkpoints.keys.sort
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

    def beginning(position)
      trace = AdaptiveRequestStats.current
      trace.cache[:copy_from_slot] = @slot if trace
      super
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
        if (restored = c[:file_restore])
          source_slot = c[:resumed] ? c[:copy_from_slot] : @slot
          restored[:reused_n] = source_slot == restored[:slot] ? @cached_tokens : 0
        end
        c[:recomputed_n] = c[:best_common_n] - @cached_tokens if c[:best_common_n]
      end
      super
    end

    def release_graph
      @stats_by_slot = @stats_last = @stats_restored = nil
      super
    end

    def drop(block)
      if (trace = AdaptiveRequestStats.current)
        position = @checkpoints.key(block) ||
                   @residents.each_value.lazy.map { |r| r.checkpoints.key(block) }.find(&:itself) ||
                   @sessions.lazy.map { |s| s.checkpoints.key(block) }.find(&:itself)
        (trace.cache[:dropped_positions] ||= []) << position if position
        trace.cache[:budget_drops] = trace.cache.fetch(:budget_drops, 0) + 1
      end
      @stats_drops = (@stats_drops || 0) + 1
      super
    end
  end
end
