# Opt-in file export policies. Called inside the core GPU lock; do not change
# PromptCache's live slot, its checkpoints or its eviction order.
module AdaptiveSlotSave
  def self.install(cache, mode)
    return if mode == 'full'
    unless cache.respond_to?(:session_for_save, true)
      raise 'slot save modes require an updated Citri core; run ./build.sh'
    end
    case mode
    when 'compact' then cache.extend(Compact)
    when 'adaptive' then cache.extend(Concurrent)
    else raise ArgumentError, 'invalid slot save mode'
    end
  end

  module Compact
    private

    def slot_save_mode = 'compact'
    def preferred_session = nil

    def session_for_save
      slot, prompt_end, points = preferred_session || super
      [slot, prompt_end, checkpoints_for_save(points, tokens_in(slot), prompt_end)]
    end

    def checkpoints_for_save(points, tokens, prompt_end)
      image = tokens.index(&:negative?)
      before_image = points.keys.select { |n| n <= image }.max if image
      # Preserve the earliest boundary even after a file restore (which
      # does not retain the system flag), and the live checkpoint alias.
      system = points.find { |_, block| block.system }&.first
      keep = [system || points.keys.min, before_image, prompt_end, tokens.size]
      points.slice(*keep.compact)
    end
  end

  module Concurrent
    include Compact
    Completion = Struct.new(:slot, :used, :continued)
    private

    def slot_save_mode = 'adaptive'

    # Fill the largest uncovered gaps using only snapshots already in RAM.
    # The live state is always written, even without a checkpoint at its end.
    def checkpoints_for_save(points, tokens, prompt_end)
      selected = super
      anchors = selected.keys | [tokens.size]
      distance = ->(n) { anchors.map { |pos| (pos - n).abs }.min }
      2.times do
        best = points.each_key.max_by { |n| [distance.call(n), n] }
        break unless best && distance.call(best) >= 16_384

        selected[best] = points.fetch(best)
        anchors << best
      end
      selected
    end

    # Snapshots and K/V transfers select a physical slot on the XTX.
    def write_session(...)
      original = @slots&.current
      super
    ensure
      @slots.use(original) if original && @slots.current != original
    end

    # A second generation can finish inside super only if this request
    # handed off the GPU. Sequential switches must keep the latest request.
    def generate_session(ids, limit, sampling, seed, reuse, system_end, timings, turn, &emit)
      before = @completed_generation
      super
    ensure
      previous = @completed_generation
      @preferred_generation = @completed_generation = nil
      if !$! && @target && @request.equal?(turn) && reuse && limit.positive?
        if @cached_tokens.zero? && !previous.equal?(before) && previous&.continued
          @preferred_generation = previous
        end
        @completed_generation = Completion.new(@slot, @used, @cached_tokens > system_end.to_i)
      end
    end

    def preferred_session
      candidate = @preferred_generation
      return unless candidate && @completed_generation.used == @used && @completed_generation.slot == @slot

      resident = @residents[candidate.slot]
      return unless resident && resident.used == candidate.used && !resident.turn&.waiting

      [candidate.slot, resident.prompt_end, resident.checkpoints]
    end

    def release_graph
      @preferred_generation = @completed_generation = nil
      super
    end
  end
end
