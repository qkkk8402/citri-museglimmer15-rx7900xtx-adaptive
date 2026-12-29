# Boundary tests for the CITRI_FULL64 capacity guard (32,767 vs 32,768).
class Citri::Engine::MuseGlimmer15::RX7900XTX
  def self.check_full64_guard!
    raise 'unexpected FULL64_MIN_CAPACITY' unless MuseGlimmer::FULL64_MIN_CAPACITY == 32_768
    raise 'unexpected stock FULL_SPLITS' unless MuseGlimmer::FULL_SPLITS == 3

    mk = lambda do |capacity, batch|
      g = MuseGlimmer.allocate
      g.instance_variable_set(:@capacity, capacity)
      g.instance_variable_set(:@batch, batch)
      g
    end

    # args layout: [q, k, v, partial, pos, dim, kvheads, repeat, tiles, chunks, ring, window]
    full_args    = [0, 0, 0, 0, 0, 128, 2, 16, 0, 0, 0, 0]
    sliding_args = [0, 0, 0, 0, 0, 128, 2, 16, 0, 0, 2560, 2048]
    gqa8_args    = [0, 0, 0, 0, 0, 128, 4, 8,  0, 0, 0, 0]

    old = ENV['CITRI_FULL64']
    begin
      # A wide full-cache batch always uses the stock three dynamic splits.
      [nil, '0', 'force'].each do |val|
        ENV['CITRI_FULL64'] = val
        g = mk.call(70_000, 512)
        raise "expected full64 off for CITRI_FULL64=#{val.inspect}" if g.send(:full64_attention?, full_args)
        raise 'expected three stock dynamic splits' unless g.send(:written_splits?, full_args) &&
                                                          g.send(:prompt_tiles, full_args) == 3
      end

      # 2. Capacity boundary: 32,767 MUST stay off; 32,768 MUST turn on
      ENV['CITRI_FULL64'] = '1'
      g_below = mk.call(32_767, 512)
      raise '32,767 must not enable full64' if g_below.send(:full64_attention?, full_args)
      raise '32,767 must use three stock dynamic splits' unless g_below.send(:written_splits?, full_args) &&
                                                                g_below.send(:prompt_tiles, full_args) == 3

      g_at = mk.call(32_768, 512)
      raise '32,768 must enable full64 for batch=512' unless g_at.send(:full64_attention?, full_args)
      raise "32,768 tiles expected 3, got #{g_at.send(:prompt_tiles, full_args)}" unless g_at.send(:prompt_tiles, full_args) == 3
      raise '32,768 must use written_splits for batch=512' unless g_at.send(:written_splits?, full_args)

      # 3. Verify16 enabled at 32,768 (off at 32,767); batch<=8, sliding ring, and GQA 8:1 stay off
      raise '32,767 must not enable full64 for batch=16' if mk.call(32_767, 16).send(:full64_attention?, full_args)
      raise '32,768 must enable full64 for batch=16' unless mk.call(32_768, 16).send(:full64_attention?, full_args)
      raise 'batch=8 must not enable full64' if mk.call(32_768, 8).send(:full64_attention?, full_args)
      raise 'sliding ring must not enable full64' if g_at.send(:full64_attention?, sliding_args)
      raise '8:1 GQA must not enable full64' if g_at.send(:full64_attention?, gqa8_args)
    ensure
      ENV['CITRI_FULL64'] = old
    end
  end

  check_full64_guard!
end
puts 'Full-attention K64 capacity guard (32,767 vs 32,768) passed'
