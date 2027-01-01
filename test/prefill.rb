# Check the matrix grids, the fused gate/up pair and the upstream gate overlap.
require 'citri/engine/museglimmer15/rx7900xtx/muse_verifier'

class Citri::Engine::MuseGlimmer15::RX7900XTX
  directory = ENV.fetch('WEIGHTS_DIR', '/usr/local/share/llm-model/muse-glimmer-1.5')
  quant = ENV.fetch('TARGET_QUANT', 'Q4_K_XL')
  model = GGUF.new(File.join(directory, "Muse-Glimmer-1.5-30B-UD-#{quant}.gguf"), recode: quant == 'Q4_K_XL')
  graph = MuseVerifierGraph.new(model, 0...1, 1024, batch: 512, split_temporaries: true)
  graph.check_prefill_ranges
  kernels = graph.instance_variable_get(:@prompt_kernels).invert
  schedules = graph.instance_variable_get(:@tails).transform_values(&:last)
  schedules[512] = graph.instance_variable_get(:@prompt_dispatches)
  step = quant == 'Q4_K_XL' ? 64 : 128
  raise 'wrong prefill schedules' unless schedules.keys == step.step(512, step).to_a
  # Upstream overlaps the gate in verification and uses the standard wide prefill order.
  verify = graph.instance_variable_get(:@verify).fetch(16).last
  schedules.merge(16 => verify).each do |width, ops|
    attention = ops.find { |id, *| kernels[id]&.first&.start_with?('muse_prompt_attention') }
    expected_overlap = width == 16
    raise "gate scheduling at #{width}" unless attention && !!attention[4] == expected_overlap
  end
  schedules.each do |width, ops|
    shaders = ops.filter_map do |id, data, groups, batches|
      name = kernels[id]&.first
      next unless %w[muse_matrix_int8 muse_matrix_swiglu muse_k_matrix_int8 muse_k_matrix_swiglu].include?(name)
      row_tile = name == 'muse_k_matrix_int8' ? 128 : 64
      raise 'wrong INT8 grid' unless groups * row_tile == data.unpack('L16')[9] && batches * 64 == width
      name
    end
    expect_int8 = quant == 'Q4_K_XL' || (quant == 'Q5_K_M' && ENV['CITRI_K_STRIPS'] != '0')
    raise 'missing projection' if expect_int8 && shaders.uniq.size != 2
  end
  puts "#{quant} prefill grids passed"
end
