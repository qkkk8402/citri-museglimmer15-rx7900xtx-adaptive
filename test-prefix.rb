require_relative 'prefix'

class Citri::Engine::MuseGlimmer15::RX7900XTX
  class PrefixProbe < Citri::PromptCache
    prepend AgentPrefix
    attr_reader :segments, :checkpoints

    def initialize(budget: 2, file: false)
      super(8192)
      @budget, @file_backed, @header_end = budget, file, 42
      @segments = []
    end

    def generate(ids, limit, reuse:)
      prefill_segment(ids, 0, ids.size - 1, nil)
      checkpoint(ids.size - 1)
    end

    def prefill_segment(ids, pos, stop, timings, checkpoint: true)
      @segments << [pos, stop]
    end

    def state_bytes = 1
    def snapshot(defer:) = @segments.last.last
    def checkpoint(position)
      @checkpoints = {position => snapshot(defer: true)}
    end
  end

  ids = [0]*778 + [42] + [1]*21
  probe = PrefixProbe.new
  probe.generate(ids, 10, reuse: true)
  raise unless probe.segments == [[0,779],[779,799]] && probe.checkpoints == {779=>779,799=>799}
  raise unless probe.send(:reusable, ids, probe.checkpoints, ids.first(779)+[2], 779) == 779
  raise unless probe.send(:reusable, ids, probe.checkpoints, ids.first(778)+[2,1], 779).zero?
  [[{},false,ids],[{budget:1},true,ids],[{file:true},true,ids],[{},true,[1]*800],
   [{},true,[42]+[1]*799]].each do |options,reuse,tokens|
    probe = PrefixProbe.new(**options)
    probe.generate(tokens, 10, reuse: reuse)
    raise unless probe.segments == [[0,799]] && probe.checkpoints.keys == [799]
  end
  puts 'Header checkpoint and rollback checks passed'
end
