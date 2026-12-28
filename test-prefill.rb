# Check the actual matrix grids, including the fused gate/up pair.
require 'citri/engine/museglimmer15/rx7900xtx/muse_verifier'

class Citri::Engine::MuseGlimmer15::RX7900XTX
  directory = ENV.fetch('WEIGHTS_DIR', '/usr/local/share/llm-model/muse-glimmer-1.5')
  quant = ENV.fetch('TARGET_QUANT', 'Q4_K_XL')
  model = GGUF.new(File.join(directory, "Muse-Glimmer-1.5-30B-UD-#{quant}.gguf"), recode: quant != 'IQ4_XS')
  graph = MuseVerifierGraph.new(model, 0...1, 1024, batch: 512, split_temporaries: true)
  graph.check_prefill_ranges
  kernels = graph.instance_variable_get(:@prompt_kernels).invert
  schedules = graph.instance_variable_get(:@tails).transform_values(&:last)
  schedules[512] = graph.instance_variable_get(:@prompt_dispatches)
  enabled = MuseGlimmer::IQ4_PREFILL
  expected = enabled ? [128, 192, 256, 384, 512] : [128, 256, 384, 512]
  raise 'wrong prefill schedules' unless schedules.keys == expected
  # #13 controls wide prefill only; 16-row verification overlap is upstream.
  verify = graph.instance_variable_get(:@verify).fetch(16).last
  schedules.merge(16 => verify).each do |width, ops|
    attention = ops.find { |id, *| kernels[id]&.first&.start_with?('muse_prompt_attention') }
    expected_overlap = width == 16 ? true : ENV['CITRI_GATE_BESIDE'] != '0'
    raise "gate scheduling at #{width}" unless attention && !!attention[4] == expected_overlap
  end
  schedules.each do |width, ops|
    shaders = ops.filter_map do |id, data, groups, batches|
      name = kernels[id]&.first
      if %w[muse_matrix_int8 muse_matrix_swiglu].include?(name)
        raise 'wrong INT8 grid' unless groups * 64 == data.unpack('L16')[9] && batches * 64 == width
        next name
      end
      next unless name&.start_with?('iq4_prefill_')
      raise 'unexpected tuned projection' unless enabled && width >= 128
      panel = width == 192 ? 192 : 128
      raise 'wrong panel size' unless name.start_with?("iq4_prefill_#{panel}")
      rows = data.unpack('L16')[9]
      tile = name.end_with?('_swiglu') ? 32 : 64
      raise 'wrong matrix grid' unless groups * tile == rows && batches * panel == width
      name
    end
    raise 'missing projection' if (enabled || quant == 'Q4_K_XL') && shaders.uniq.size != 2
  end
  puts "#{quant} prefill grids passed"
end
