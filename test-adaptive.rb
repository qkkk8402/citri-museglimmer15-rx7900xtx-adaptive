class Citri::Engine::MuseGlimmer15::RX7900XTX
  raise "layer group" unless MuseGlimmer::LAYERS_PER_GROUP == ENV.fetch("CITRI_XTX_GROUP_LAYERS", "8").to_i
  modes = MuseVerifierGraph::WIDTH_MODES.values + MuseVerifierGraph::TAIL_MODES.values +
          [MuseVerifierGraph::MOVE_MODE, Compute::SAVE_STATE, Compute::LOAD_STATE]
  raise 'duplicate Vulkan mode' unless modes.uniq == modes && modes.all? { |x| (2..30).cover?(x) }
  raise 'missing width' unless MuseVerifierGraph::WIDTH_MODES.keys.sort == [2,3,4,5,6,7,8,16]
  raise 'lattice size' unless MuseDrafter::PROPOSALS + MuseDrafter::REST == 15
  raise 'sparse session alignment' unless (MuseGlimmer::PAGE_WORDS * 4 % 65536).zero?
  raise 'unexpected candidate override' unless DFlash2.method(:tree).owner == DFlash2.singleton_class
end
puts 'Adaptive schedules, alignment and upstream tree selection passed'
