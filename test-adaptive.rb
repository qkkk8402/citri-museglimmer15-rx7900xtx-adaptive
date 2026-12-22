require 'citri/engine/museglimmer15/rx7900xtx'
class Citri::Engine::MuseGlimmer15::RX7900XTX
  modes=MuseVerifierGraph::WIDTH_MODES.values + MuseVerifierGraph::TAIL_MODES.values + [Compute::SAVE_STATE,Compute::LOAD_STATE]
  raise 'duplicate Vulkan mode' unless modes.uniq==modes && modes.all? { |x| (2..30).cover?(x) }
  raise 'missing width' unless MuseVerifierGraph::WIDTH_MODES.keys==(2..16).to_a
  raise 'lattice size' unless MuseDrafter::PROPOSALS==15
  sample=Object.new
  def sample.greedy_throughout? = true
  def sample.temperature = 0.0
  def sample.after_token(id) = self
  fake=Struct.new(:raw) { def lattice(pos,anchor) = raw }
  ENV['CITRI_WIDE_MIN']='0.65'
  [0,1,6,7,8,9,10,14,15].each do |n|
    raw=(0...15).map do |i|
      logits=[i<n ? 12.0 : 0.0] + [0.0]*15
      ((1..16).to_a+logits*16).pack('e*')
    end.join
    proposals=DFlash2.propose(fake.new(raw),0,0,16,sample,Random.new(1),0.35)
    raise "cutoff #{n}" unless proposals.size==(n.between?(8,9) ? 7 : n)
  end
end
puts 'Mode, lattice and adaptive proposal checks passed'
