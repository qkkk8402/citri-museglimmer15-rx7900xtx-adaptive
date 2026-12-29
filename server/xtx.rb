require_relative 'engine_options'
require_relative '../k_strips/k_strips'

# The upstream verifier owns tree attention, KV moves and feature injection.
class Citri::Engine::MuseGlimmer15::RX7900XTX
  # CPU image encoding uses the handle already opened for tokenization.
  # GPU mode uses upstream's gate, which manages the prefill workspace.
  module CpuImages
    def gpu_bytes = 0
    private
    def encoder = @cpu
  end
  Images.prepend(CpuImages) unless ENV['CITRI_VISION_GPU'] == '1'

  module LocalWidth
    def widest
      return 8 if AdaptiveEngineOptions.fixed_verification?
      super
    end
  end
  MuseVerifier.prepend(LocalWidth)

  module BlockingWait
    def run_chain(chain, count, mode, poll = false)
      super(chain, count, mode, false)
    end
  end
  Compute.singleton_class.prepend(BlockingWait) if AdaptiveEngineOptions.blocking_wait?
end
