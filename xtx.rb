# For the 24 GiB XTX, text only, 131072 context. Keep the prefill workspace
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
    def set_tail_resident(on_device)
      super if on_device
    end
  end
  MuseVerifier.prepend(KeepPrefill)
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
