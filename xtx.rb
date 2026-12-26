# The upstream verifier owns tree attention, KV moves and feature injection.
class Citri::Engine::MuseGlimmer15::RX7900XTX
  module LocalShaders
    def shader_path(name)
      return super unless name.start_with?('iq4_prefill_') ||
                          %w[muse_verify_rows16 muse_verify_rows_swiglu16].include?(name)
      File.join(ENV.fetch('CITRI_XTX_SPV'), "#{name}.spv")
    end
  end
  Graph.prepend(LocalShaders) if ENV['CITRI_XTX_SPV']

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
      return 8 if ENV['MODE'] == 'fixed' || ENV['CITRI_TREE_LIMIT8'] == '1'
      return 16 if ENV['CITRI_TREE'] == '1'
      super
    end
  end
  MuseVerifier.prepend(LocalWidth)

  module BlockingWait
    def run_chain(chain, count, mode, poll = false)
      super(chain, count, mode, false)
    end
  end
  Compute.singleton_class.prepend(BlockingWait) if ENV['CITRI_XTX_POLL'] == '0'

  if ENV["CITRI_FAST_GREEDY"] == "1"
    require_relative "greedy"
    DFlash2.singleton_class.prepend(GreedyProposals)
  end

  if ENV['CITRI_PIECE_CACHE'] == '1'
    require_relative 'token-cache'
    Vocab.singleton_class.prepend(CachedTokens)
  end
end
require_relative 'iq4-tree' if ENV['CITRI_TREE'] == '1'
