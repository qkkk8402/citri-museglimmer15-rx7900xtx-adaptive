require 'minitest/autorun'
require_relative 'iq4-tree'

class ExperimentTreeTest < Minitest::Test
  Engine = Citri::Engine::MuseGlimmer15::RX7900XTX
  class Draft
    attr_reader :rests
    def initialize
      @rests = 0
      @rows = 15.times.map do |depth|
        ids = (100 + depth * 16...116 + depth * 16).to_a
        scores = [0, 0, *[-20] * 14]
        (ids + scores * 16).pack('e*')
      end
    end
    def lattice(*) = @rows.first(7).join
    def rest_lattice
      @rests += 1
      @rows.drop(7).join
    end
  end

  def test_experiment_policy
    draft = Draft.new
    d = Engine::DFlash2
    sampling = Engine::Sampling.new(temperature: 0)
    ids, parents, = d.tree(draft, 0, 1, 8, sampling, d::Pace.new)
    assert_equal [100, 116, 132, 101, 116, 117, 117], ids
    assert_equal [nil, 0, 1, 2, 0, 4, 1, 4], parents
    assert_equal 0, draft.rests
    ids, parents, = d.tree(draft, 0, 1, 16, sampling, d::Pace.new)
    assert_equal 15, ids.size
    assert_equal 1, draft.rests
    assert parents.drop(1).each_with_index.all? { |parent, i| parent <= i }
  end

  def test_nongreedy_uses_upstream
    d = Engine::DFlash2
    args = [Draft.new, 0, 1, 16, Engine::Sampling.new(temperature: 1), d::Pace.new]
    assert_equal d.method(:tree).super_method.call(*args), d.tree(*args)
  end
end
