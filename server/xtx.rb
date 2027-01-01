require_relative 'engine_options'
require_relative '../k_strips/k_strips'

# The upstream verifier owns tree attention, KV moves and feature injection.
class Citri::Engine::MuseGlimmer15::RX7900XTX
  class MusePromptCache
    # Fixed configuration only. Session contents and occupancy stay server-side.
    def adaptive_settings
      {gpu_sessions: resident_sessions, session_bytes: session_bytes, cache_size_mib: @budget / 2**20,
       cache_storage: @file_backed ? 'file' : 'ram', share_drafter: @share_drafter,
       gpu_queue: @graphics_queue ? 'graphics' : 'compute'}.compact
    end
  end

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
