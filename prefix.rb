class Citri::Engine::MuseGlimmer15::RX7900XTX
  # Preserve a reusable checkpoint inside the common system/tool header.
  # Core session selection still requires the same key and an exact token prefix.
  module AgentPrefix
    def generate(ids, limit, reuse:, **options, &emit)
      @reuse_header = reuse
      super
    end

    private

    def prefill_segment(ids, pos, stop, timings, checkpoint: true)
      if pos.zero?
        @header_position = nil
        if @reuse_header && !@file_backed && checkpoint && stop >= 512 && @budget >= 2 * state_bytes
          @header_end ||= Vocab.tokens(@vocab, '<|eot|>', true, false).fetch(0)
          boundary = ids.index(@header_end)
          cut = boundary && boundary + 1
          if cut && cut >= 512 && cut < stop
            super(ids, pos, cut, timings, checkpoint: true)
            trim_parked(@session_limit - 1, 2 * state_bytes)
            @checkpoints[cut] = snapshot(defer: true)
            @header_position = pos = cut
          end
        end
      end
      super(ids, pos, stop, timings, checkpoint: checkpoint)
    end

    def checkpoint(position)
      header = @checkpoints[@header_position] if @header_position
      super
      return unless header && !@checkpoints.key?(@header_position)
      return if (@checkpoints.size + 1) * state_bytes + parked_bytes > @budget
      self.checkpoints = { @header_position => header }.merge(@checkpoints)
    end
  end
end
