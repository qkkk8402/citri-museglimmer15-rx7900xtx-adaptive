require_relative 'cvec'
class Citri::Engine::MuseGlimmer15::RX7900XTX
  dir = ENV.fetch('WEIGHTS_DIR','/usr/local/share/llm-model/muse-glimmer-1.5')
  ControlVector.install(%w[--cvec-mode project], dir)
  model = GGUF.new(File.join(dir,'Muse-Glimmer-1.5-30B-UD-Q4_K_XL.gguf'))
  (0...52).step(4) do |start|
    graph = MuseVerifierGraph.new(model, start...start+4, 131072, batch: 512)
    units = graph.instance_variable_get(:@norm_units).select { |_,_,_,a| a.size == 10 }
    expected = start.zero? ? 3 : 4
    raise "control units #{start}: #{units.size}" unless units.size == expected
    raise 'missing vector offset' unless units.all? { |_,_,_,a| a[9].positive? }
    dirs = graph.instance_variable_get(:@directions)
    raise "directions #{start}: #{dirs&.size}" unless dirs&.size == expected
    ops = graph.instance_variable_get(:@dispatches).select { |k,_,a| k == 0 && a[0] == 43 }
    raise 'unexpected standalone projection' unless ops.empty?
    raise unless graph.send(:shader_path,'decode_muse').end_with?('/project.spv')
    raise unless graph.send(:shader_path,'muse_norm_scalar').end_with?('/muse_norm_scalar_project.spv')
  end
  puts '51 fused target projections scheduled'
end
