# Resolve only local projectors. No downloads, backend initialization or encoding here.
module VisionConfig
  module_function

  def configure(model, env = ENV)
    # Native mtmd checks for presence, so a string value of "0" still enables GPU.
    env.delete('CITRI_VISION_GPU')
    mode = env.fetch('VISION', 'auto')
    return {vision: false, mmproj: nil} if mode == 'off'
    raise ArgumentError, 'VISION must be auto, gpu, cpu or off' unless %w[auto gpu cpu].include?(mode)

    path = env['MMPROJ']
    unless path
      candidates = %w[Q8_0 Q4_K_M BF16].map do |quant|
        File.join(File.dirname(model), "mmproj-Muse-Glimmer-1.5-30B-#{quant}.gguf")
      end
      path = candidates.find { |file| File.file?(file) }
      return {vision: false, mmproj: nil} if !path && mode == 'auto'
    end
    unless path && File.file?(path) && File.readable?(path) && File.size?(path) && !File.exist?("#{path}.aria2")
      raise ArgumentError, "Missing or incomplete vision projector: #{path || 'set MMPROJ'}"
    end
    info = Citri::Engine::MuseGlimmer15::RX7900XTX::GGUF.new(path).metadata
    unless info['clip.vision.projector_type'] == 'muse-glimmer-1.5' && info['clip.vision.projection_dim'] == 6656
      raise ArgumentError, "Expected Muse Glimmer 1.5 30B mmproj (6656 dimensions): #{path}"
    end
    mode = File.size(path) > 3 * 1024**3 ? 'cpu' : 'gpu' if mode == 'auto'
    env['CITRI_VISION_GPU'] = '1' if mode == 'gpu'
    {vision: true, mmproj: path}
  end
end
