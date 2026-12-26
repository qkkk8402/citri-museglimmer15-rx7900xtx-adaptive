# Check the actual matrix grids, including the fused gate/up pair.
ENV['CITRI_XTX_TAILS'] = '1'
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
  schedules.each do |width, ops|
    shaders = ops.filter_map do |id, data, groups, batches|
      name = kernels[id]&.first
      next unless name&.start_with?('iq4_prefill_')
      raise 'unexpected tuned projection' unless enabled && width >= 128
      panel = width == 192 ? 192 : 128
      raise 'wrong panel size' unless name.start_with?("iq4_prefill_#{panel}")
      rows = data.unpack('L16')[9]
      tile = name.end_with?('_swiglu') ? 32 : 64
      raise 'wrong matrix grid' unless groups*tile == rows && batches*panel == width
      name
    end
    raise 'missing projection' if enabled && width >= 128 && shaders.uniq.size != 2
  end
  puts "#{quant} prefill grids passed"
end
