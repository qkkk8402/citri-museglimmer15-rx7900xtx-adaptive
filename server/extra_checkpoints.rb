# Both the core and the drafter use next_stop to plan the same prefill segments.
module ExtraCheckpoints
  private

  def begin_prompt
    super
    @first_image = @request.ids.index(&:negative?) if ENV['CITRI_CHECKPOINTS'] == 'image'
  end

  def next_stop(pos)
    stop = super
    return stop unless @system_end && pos >= @system_end

    if ENV['CITRI_CHECKPOINTS'] == '16k'
      # Avoid an extra snapshot right before an existing one.
      return pos + 16_384 if stop - pos >= 16_384 + 512
    elsif @first_image && @first_image - pos >= 4096
      # Leave room for the image wrapper and keep full 512-token batches.
      edge = pos + (@first_image - pos - 32) / 512 * 512
      return edge if edge <= stop - 512
    end
    stop
  end
end
