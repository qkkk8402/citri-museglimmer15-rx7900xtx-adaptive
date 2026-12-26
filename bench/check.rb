# Exercise the 0.4.1 layout and shader selection without GPU allocation.
require_relative 'routes'

class Citri::Engine::MuseGlimmer15::RX7900XTX
  route = ENV.fetch('BENCH_ROUTE')
  quant = ENV.fetch('TARGET_QUANT')
  dir = ENV.fetch('WEIGHTS_DIR', '/usr/local/share/llm-model/muse-glimmer-1.5')
  compact = quant == 'IQ4_XS'
  target = GGUF.new(File.join(dir, "Muse-Glimmer-1.5-30B-UD-#{quant}.gguf"), recode: !compact)
  group = MuseVerifierGraph.new(target, 0...1, 131072, batch: 512)
  kernels = group.instance_variable_get(:@prompt_kernels).invert
  names = group.instance_variable_get(:@verify).fetch(8).last.filter_map do |id, *|
    kernels[id]&.first
  end
  prefix = compact ? 'muse_verify_rows' : 'muse_rows'
  ["#{prefix}8", "#{prefix}_swiglu8"].each do |shader|
    raise "missing #{shader}: #{names.uniq}" unless names.include?(shader)
    path = group.send(:shader_path, shader)
    raise path unless File.file?(path)
    overridden = File.expand_path(path) == File.expand_path("../build/bench/#{shader}.spv", __dir__)
    raise path unless overridden == (route == 'stride')
  end
  puts "#{quant} #{route} OK"
end
