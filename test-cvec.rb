require_relative 'cvec'

class Citri::Engine::MuseGlimmer15::RX7900XTX
  class ControlVectorTest
    def initialize(directory)
      @directory = directory
      @path = File.join(directory, ControlVector::FILE)
      @vector = GGUF.new(@path)
      quant = ENV.fetch('TARGET_QUANT', 'Q4_K_XL')
      @model = GGUF.new(File.join(directory, "Muse-Glimmer-1.5-30B-UD-#{quant}.gguf"), recode: quant == 'Q4_K_XL')
    end

    def run
      saved = ENV['CITRI_NORM_ADD']
      saved_path = ENV['CITRI_CVEC']
      saved_scale = ENV['CITRI_CVEC_SCALE']
      ENV.delete('CITRI_NORM_ADD')

      ENV.delete('CITRI_CVEC')
      ControlVector.install([], @directory)
      raise 'unexpected default projection' if MuseGlimmer.ancestors.include?(ControlVector)

      ENV['CITRI_CVEC'] = ''
      ENV['CITRI_CVEC_SCALE'] = '0.5'
      ControlVector.install([], @directory)
      raise 'empty environment path enabled projection' if MuseGlimmer.ancestors.include?(ControlVector)

      ENV['CITRI_CVEC'] = @path
      ENV['CITRI_CVEC_SCALE'] = '0'
      ControlVector.install([], @directory)
      raise 'zero environment scale enabled projection' if MuseGlimmer.ancestors.include?(ControlVector)

      ENV['CITRI_CVEC_SCALE'] = '0.5'
      ControlVector.install([], @directory)
      verify_group(0...4, [1, 2, 3], 0.5)

      invalid_path = File.join(@path, 'missing.gguf')
      ENV['CITRI_CVEC'] = invalid_path
      ControlVector.install(%w[--cvec-mode project], @directory)
      unless ENV['CITRI_CVEC'] == invalid_path && ENV['CITRI_CVEC_SCALE'] == '0.5'
        raise 'CLI changed environment projection settings'
      end
      (0...52).step(4) do |start|
        layers = start...start+4
        verify_group(layers, layers.to_a - [0], 1.0)
      end

      ControlVector.install(
        ['--cvec-mode', 'project', '--control-vector-scaled', "#{@path}:0.5",
         '--control-vector-layer-range', '2', '5'], @directory
      )
      verify_group(0...4, [2, 3], 0.5)
      verify_group(4...8, [4, 5], 0.5)
      verify_group(8...12, [], 0.5)

      ENV['CITRI_NORM_ADD'] = '0'
      verify_group(0...4, [2, 3], 0.5, fallback: 3)
      verify_group(4...8, [4, 5], 0.5)
      puts 'Control vector layer mapping, GGUF payload, range and fallback verified'
    ensure
      ENV['CITRI_CVEC'] = saved_path
      ENV['CITRI_CVEC_SCALE'] = saved_scale
      ENV['CITRI_NORM_ADD'] = saved
    end

    private

    def verify_group(layers, expected_layers, scale, fallback: nil)
      graph = MuseVerifierGraph.new(@model, layers, 131072, batch: 512)
      weights = graph.instance_variable_get(:@weights)
      branch_weights = layers.to_h do |layer|
        [weights.fetch("blk.#{layer}.post_ffw_norm.weight").first, layer]
      end
      kernels = graph.instance_variable_get(:@prompt_kernels)
      norm = kernels.fetch(['muse_norm_scalar', nil, nil])
      dispatches = graph.instance_variable_get(:@dispatches)
      projections = dispatches.filter_map do |kernel, _, params|
        next unless kernel == norm && params[14].positive?
        [branch_weights.fetch(params[1]), params[14]]
      end
      expected_fused = expected_layers - [fallback]
      unless projections.map(&:first) == expected_fused
        raise "group #{layers}: expected fused layers #{expected_fused}, got #{projections.map(&:first)}"
      end

      [8, 16].each do |width|
        _, _, schedule = graph.instance_variable_get(:@verify).fetch(width)
        prompt_projections = schedule.filter_map do |kernel, packed, _, rows|
          next unless kernel == norm
          params = packed.unpack('L16')
          next unless params[14].positive?
          raise "width #{width}: invalid norm dispatch" unless rows == width && [0, width].include?(params[13])
          [branch_weights.fetch(params[1]), params[14]]
        end
        raise "width #{width}: control-vector mapping differs from decode" unless prompt_projections == projections
      end

      standalone = dispatches.select { |kernel, _, params| kernel == 0 && params[0] == 43 }
      if fallback
        raise "group #{layers}: expected one fallback projection" unless standalone.size == 1
        _, count, (_, residual, offset, width) = standalone.first
        unless count == 1 && residual == graph.checkpoints.fetch(fallback) && width == 6656
          raise "group #{layers}: invalid fallback projection"
        end
        projections << [fallback, offset]
      elsif !standalone.empty?
        raise "group #{layers}: unexpected fallback projection"
      end

      directions = graph.instance_variable_get(:@directions) || {}
      unless directions.keys.sort == projections.map(&:last).sort
        raise "group #{layers}: expected one upload per projection"
      end
      File.open(@path, 'rb') do |io|
        projections.each do |layer, offset|
          raise "layer #{layer}: invalid vector offset" unless offset.positive? && (offset % 4).zero?
          tensor = @vector.tensors.fetch("direction.#{layer}")
          expected = io.pread(6656 * 4, tensor.offset) + [scale].pack('e')
          raise "layer #{layer}: vector data mismatch" unless directions.fetch(offset) == expected
        end
      end
      raise 'wrong decode shader' unless graph.send(:shader_path, 'decode_muse').end_with?('/project.spv')
      unless graph.send(:shader_path, 'muse_norm_scalar').end_with?('/muse_norm_scalar_project.spv')
        raise 'wrong fused norm shader'
      end
    end
  end

  ControlVectorTest.new(ENV.fetch('WEIGHTS_DIR', '/usr/local/share/llm-model/muse-glimmer-1.5')).run
end
