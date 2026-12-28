# Inspect the real target schedules without creating a Vulkan device.
require 'citri/engine/museglimmer15/rx7900xtx/muse_verifier'

class Citri::Engine::MuseGlimmer15::RX7900XTX
  directory = ENV.fetch('WEIGHTS_DIR', '/usr/local/share/llm-model/muse-glimmer-1.5')
  quant = ENV.fetch('TARGET_QUANT', 'Q4_K_XL')
  model = GGUF.new(File.join(directory, "Muse-Glimmer-1.5-30B-UD-#{quant}.gguf"), recode: quant != 'IQ4_XS')
  requested = ENV['CITRI_IQ4_ROWS16']
  schedules = lambda do |enabled|
    ENV['CITRI_IQ4_ROWS16'] = enabled
    graph = MuseVerifierGraph.new(model, 0...1, 1024, batch: 128)
    kernels = graph.instance_variable_get(:@prompt_kernels).invert
    graph.instance_variable_get(:@verify).transform_values do |_, _, dispatches|
      dispatches.filter_map do |id, data, groups, batches|
        shader = kernels[id]&.first
        next unless shader&.match?(/\A(?:tile_prompt|muse_verify_(?:rows|int8|swiglu))/)
        params = data.unpack('L16')
        [shader, params[3], params[4], params[5], params[9], params[12], groups, batches]
      end
    end
  end

  baseline = schedules.call('0')
  actual = schedules.call(requested)
  raise 'width-8 projection schedule changed' unless actual.fetch(8) == baseline.fetch(8)
  rows8 = actual.fetch(8).select { |shader, *| shader.match?(/\Amuse_verify_rows(?:_swiglu)?8\z/) }
  unless rows8.all? { |_, _, _, _, rows, tokens, groups, batches| [tokens, groups, batches] == [8, rows / 8, 1] }
    raise 'incorrect width-8 projection dispatches'
  end

  expected = quant == 'IQ4_XS' && requested == '1' &&
    ENV['CITRI_MUSE_VERIFY_ROWS'] != '0' && ENV['CITRI_MUSE_VERIFY_TILE'] != '1'
  wide = actual.fetch(16).select { |shader, *| shader.match?(/\Amuse_verify_rows(?:_swiglu)?16\z/) }
  if expected
    raise 'missing single or SwiGLU projection' unless rows8.map(&:first).uniq.size == 2
    expected_wide = rows8.map do |shader, cols, first, second, rows, *|
      [shader.sub(/8\z/, '16'), cols, first, second, rows, 16, rows / 8, 1]
    end
    raise 'incorrect width-16 projection dispatches' unless wide == expected_wide
  else
    raise 'width-16 projection schedule changed' unless actual.fetch(16) == baseline.fetch(16) && wide.empty?
  end
  puts "#{quant}: width 8 unchanged, #{wide.size} wide verification projections"
end
