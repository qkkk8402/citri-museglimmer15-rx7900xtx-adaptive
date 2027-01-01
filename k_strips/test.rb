# Unit tests for the standalone K-strips extension (no GPU required).
class Citri::Engine::MuseGlimmer15::RX7900XTX
  native = KStrips.native!

  # Verify Q4_K / Q5_K / Q6_K packing succeeds and preserves exact byte size.
  { 12 => 144, 13 => 176, 14 => 210 }.each do |type, block_bytes|
    cols, rows = 512, 32
    bytes = (cols / 256) * block_bytes * rows
    src = Array.new(bytes) { |i| (i * 37 + 13) & 0xff }.pack('C*')
    dst = "\0".b * bytes
    status = native.pack(type, src, dst, cols, rows)
    raise "pack failed for type #{type}: #{status}" unless status.zero?
    raise "pack wrote all zeros for type #{type}" if dst.bytes.all?(&:zero?)
  end

  # IQ projections use format numbers above the K-strip range since #41.
  graph = MuseGlimmer.allocate
  MuseGlimmer::DENSE_TYPES.each do |type|
    format = MuseGlimmer::TILES.fetch(type).first
    [MuseGlimmer::DENSE_UNITS, MuseGlimmer::DENSE_PLAIN].each do |offset|
      shader = graph.send(:projection_shader, format + offset, 0)
      raise "wrong IQ projection: #{shader}" unless shader.start_with?('muse_dense_')
    end
  end

  # Verify DFlash2.verify_ms keeps upstream Q4 values by default and switches for k_strips.
  q4_wide = DFlash2.verify_ms(1024, true)
  q4_narrow = DFlash2.verify_ms(1024, false)
  ks_wide = DFlash2.verify_ms(1024, true, k_strips: true)
  ks_narrow = DFlash2.verify_ms(1024, false, k_strips: true)
  raise 'Q4 verify_ms changed' unless (q4_wide - (19.97 + 53.8e-6 * 1024 + 295e-6 * 1024)).abs < 1e-9
  raise 'Q4 narrow verify_ms changed' unless (q4_narrow - (19.77 + 25.4e-6 * 1024 + 160e-6 * 1024)).abs < 1e-9
  raise 'k_strips wide verify_ms wrong' unless (ks_wide - (24.78 + 69.8e-6 * 1024 + 451e-6 * 1024)).abs < 1e-9
  raise 'k_strips narrow verify_ms wrong' unless (ks_narrow - (23.58 + 32.8e-6 * 1024 + 472e-6 * 1024)).abs < 1e-9

  # Verify all 12 compiled shaders exist in build/optimized/.
  shaders = %w[muse_k_matrix_int8 muse_k_matrix_swiglu muse_k_verify_int8 muse_k_verify_swiglu] +
            [1, 2, 4, 8].flat_map { |t| ["muse_k_rows#{t}", "muse_k_rows_swiglu#{t}"] }
  shaders.each do |name|
    path = KStrips.shader(name)
    raise "missing shader #{name}" unless File.size?(path)
  end

  # Verify Q5_K_M / Q4_K_XL graph routing if models exist.
  directory = ENV.fetch('WEIGHTS_DIR', '/usr/local/share/llm-model/muse-glimmer-1.5')
  q5_path = File.join(directory, 'Muse-Glimmer-1.5-30B-UD-Q5_K_M.gguf')
  if File.file?(q5_path)
    q5 = GGUF.new(q5_path, recode: false)
    g5 = MuseVerifierGraph.new(q5, 0...1, 1024, batch: 512, split_temporaries: true)
    raise 'Q5_K_M should use k_strips' unless g5.k_strips_used?
    raise 'Q5_K_M should be wide' unless g5.wide?
    raise 'Q5_K_M should not reserve @expanded' unless g5.instance_variable_get(:@expanded).nil?

    saved = ENV['CITRI_K_STRIPS']
    begin
      ENV['CITRI_K_STRIPS'] = '0'
      g5_off = MuseVerifierGraph.new(q5, 0...1, 1024, batch: 512, split_temporaries: true)
      raise 'CITRI_K_STRIPS=0 should disable k_strips' if g5_off.k_strips_used?
      raise 'CITRI_K_STRIPS=0 should not be wide' if g5_off.wide?
    ensure
      ENV['CITRI_K_STRIPS'] = saved
    end
  end

  q4_path = File.join(directory, 'Muse-Glimmer-1.5-30B-UD-Q4_K_XL.gguf')
  if File.file?(q4_path)
    q4 = GGUF.new(q4_path, recode: true)
    g4 = MuseVerifierGraph.new(q4, 0...1, 1024, batch: 512, split_temporaries: true)
    raise 'Q4_K_XL must not use k_strips' if g4.k_strips_used?
    raise 'Q4_K_XL must stay wide' unless g4.wide?
  end

  puts 'K-strips native packer, shader resolution, verify_ms and graph routing passed'
end
