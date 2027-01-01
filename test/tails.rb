# No GPU required. Verify row selection at each padding boundary.
require 'citri/engine/museglimmer15/rx7900xtx/muse_verifier'
class TailProbe < Citri::Engine::MuseGlimmer15::RX7900XTX::MuseVerifier
  attr_reader :calls, :widest
  def initialize(batch, widest: 16)
    @batch, @capacity, @position, @calls = batch, 131072, 0, []
    @widest = widest
    @tail_widths = [128, 256, 384] # Compact projections. Upstream tests cover 64-token strips.
  end
  def set_tail_resident(*) = nil
  def forward(ids, mode, head, pad: ids.size)
    raise if head
    @calls << [mode, pad]
    @position += ids.size
  end
end
{64=>[26,128],128=>[26,128],129=>[27,256],192=>[27,256],193=>[27,256],256=>[27,256],257=>[28,384],
 384=>[28,384],385=>[1,512],512=>[1,512]}.each do |n,expected|
  probe=TailProbe.new(512)
  ranges=[]
  probe.prefill(Array.new(512+n,1),tails:true) { |pos,count| ranges << [pos,count] }
  raise "tail #{n}" unless probe.calls == [[1,512],expected] && ranges == [[0,512],[512,n]]
end
probe=TailProbe.new(256)
probe.prefill(Array.new(257,1),tails:true)
raise unless probe.calls == [[1,256],[0,1]]
puts '11 prefill boundary checks passed'

modes = Citri::Engine::MuseGlimmer15::RX7900XTX::MuseVerifierGraph::WIDTH_MODES
[8, 16].each do |widest|
  (1...TailProbe::TAIL_BATCH).each do |n|
    probe = TailProbe.new(512, widest: widest)
    ranges = []
    probe.prefill(Array.new(512 + n, 1), tails: true) { |pos, count| ranges << [pos, count] }
    expected = Array.new(n).each_slice(widest).map do |chunk|
      padded = chunk.size > 8 ? 16 : chunk.size
      [modes.fetch(padded, 0), padded]
    end
    expected_ranges = [[0, 512]]
    (0...n).step(widest) { |offset| expected_ranges << [512 + offset, [widest, n - offset].min] }
    unless probe.calls == [[1, 512], *expected] && ranges == expected_ranges
      raise "tail #{n}, widest #{widest}"
    end
  end
end
puts "#{2 * (TailProbe::TAIL_BATCH - 1)} short prefill checks passed"
