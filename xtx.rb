# For the 24 GiB XTX, 131072 context. Keep the prefill workspace
# bound across turns and avoid the XT's drafter self-copy after every prompt.
class Citri::Engine::MuseGlimmer15::RX7900XTX
  class MuseDraft
    def reupload
      ENV['CITRI_RESIDENT_BYTES'] = '0'
      ENV['CITRI_EVICTABLE_ARENA'] = '1'
    end
  end
end
class Citri::Engine::MuseGlimmer15::RX7900XTX
  module KeepPrefill
    def set_tail_resident(on_device, for_vision: false)
      super(on_device) if on_device || for_vision
    end
  end
  MuseVerifier.prepend(KeepPrefill)

  class MusePromptCache
    def release_prefill_for_vision
      @target&.set_tail_resident(false, for_vision: true)
    end
  end

  # Citri prepares image inputs before acquiring the generation slot. Only
  # suspend the temporary prefill allocation on a GPU image cache miss.
  # mtmd closes before the next prefill binds the workspace again.
  module VisionWorkspace
    attr_writer :prompt_cache

    private

    def encode(bytes)
      return super unless @gpu
      Citri::OpenAI::SLOT.synchronize do
        @prompt_cache.release_prefill_for_vision
        super(bytes)
      end
    end
  end
  Images.prepend(VisionWorkspace)

  module AttachVisionCache
    def initialize(...)
      super
      @images.prompt_cache = @cache if @images
    end
  end
  prepend(AttachVisionCache)
end


class Citri::Engine::MuseGlimmer15::RX7900XTX
  module LocalShaders
    def shader_path(name)
      file = File.join(ENV.fetch('CITRI_XTX_SPV'), "#{name}.spv")
      !workspace_bytes && File.file?(file) ? file : super
    end
  end
  Graph.prepend(LocalShaders) if ENV['CITRI_XTX_SPV']
end
