# No GPU required. Verify row selection at each padding boundary.
ENV['CITRI_XTX_TAILS'] = '1'
require 'citri/engine/museglimmer15/rx7900xtx'
class TailProbe < Citri::Engine::MuseGlimmer15::RX7900XTX::MuseVerifier
  attr_reader :calls
  def initialize(batch)
    @batch, @capacity, @position, @calls = batch, 131072, 0, []
  end
  def set_tail_resident(*) = nil
  def forward(ids, mode, head, pad: ids.size)
    raise if head
    @calls << [mode, pad]
    @position += ids.size
  end
end
{64=>[26,128],128=>[26,128],129=>[27,256],256=>[27,256],257=>[28,384],
 384=>[28,384],385=>[1,512],512=>[1,512]}.each do |n,expected|
  probe=TailProbe.new(512)
  ranges=[]
  probe.prefill(Array.new(512+n,1),tails:true) { |pos,count| ranges << [pos,count] }
  raise "tail #{n}" unless probe.calls == [[1,512],expected] && ranges == [[0,512],[512,n]]
end
probe=TailProbe.new(256)
probe.prefill(Array.new(257,1),tails:true)
raise unless probe.calls == [[1,256],[0,1]]
puts '9 prefill boundary checks passed'

if TailProbe.const_get(:TAIL_BATCH) == 64 &&
   Citri::Engine::MuseGlimmer15::RX7900XTX::MuseVerifierGraph::WIDTH_MODES.key?(16)
  modes = Citri::Engine::MuseGlimmer15::RX7900XTX::MuseVerifierGraph::WIDTH_MODES
  [8, 16].each do |width|
    ENV['CITRI_AGENT_TAIL16'] = width == 16 ? '1' : '0'
    (1..63).each do |n|
      probe = TailProbe.new(512)
      probe.prefill(Array.new(n, 1), tails: true)
      expected = Array.new(n).each_slice(width).map { |chunk| [modes.fetch(chunk.size, 0), chunk.size] }
      raise "tail #{n}, width #{width}" unless probe.calls == expected
    end
  end
  puts '126 short prefill checks passed'
end
