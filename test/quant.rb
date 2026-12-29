class Citri::Engine::MuseGlimmer15::RX7900XTX
  directory = ENV.fetch('WEIGHTS_DIR', '/usr/local/share/llm-model/muse-glimmer-1.5')
  quant = ENV.fetch('TARGET_QUANT', 'Q4_K_XL')
  target = GGUF.new(File.join(directory, "Muse-Glimmer-1.5-30B-UD-#{quant}.gguf"), recode: quant == 'Q4_K_XL')
  draft = GGUF.new(File.join(directory, 'dflash-Muse-Glimmer-1.5-30B-Q4_K_M.gguf'))
  graph = MuseDrafter.new(draft, target, 131072, sources: [0]*5)
  kernels = graph.instance_variable_get(:@prompt_kernels).invert
  schedules = [graph.instance_variable_get(:@prompt_dispatches),
               graph.instance_variable_get(:@part_schedules).fetch(MuseDrafter::REST_MODE).last]
  head = if quant == 'Q4_K_XL' then 'muse_rows8'
         elsif ENV['CITRI_K_STRIPS'] == '0' then 'muse_verify_rows8'
         else 'muse_k_rows8'
         end
  widths = schedules.flat_map do |ops|
    ops.filter_map do |id, data, *_|
      params = data.unpack('L16')
      params[12] if kernels[id]&.first == head && params[9] == target.tensors.fetch('output.weight').dims.last
    end
  end
  raise "unexpected #{head} dispatches #{widths}" unless widths == [7, 8]
  puts "#{quant} #{head} two-stage draft projection passed"
end
