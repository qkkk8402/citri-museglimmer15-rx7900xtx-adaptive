require 'minitest/autorun'
require_relative '../server/extra_checkpoints'

class CheckpointsTest < Minitest::Test
  class Plan
    def initialize(ids, system_end)
      @request = Struct.new(:ids).new(ids)
      @system_end = system_end
      begin_prompt
    end

    def begin_prompt; end
    def next_stop(pos) = [@system_end, @request.ids.size].compact.select { |n| n > pos }.min
    prepend ExtraCheckpoints
    def stop(pos) = next_stop(pos)
  end

  def setup
    @old = ENV['CITRI_CHECKPOINTS']
  end

  def teardown
    ENV['CITRI_CHECKPOINTS'] = @old
  end

  def test_image
    ENV['CITRI_CHECKPOINTS'] = 'image'
    ids = Array.new(12_000, 1)
    assert_equal 12_000, Plan.new(ids, 146).stop(146)
    ids[9903] = -1
    plan = Plan.new(ids, 146)
    assert_equal 146, plan.stop(0)
    assert_equal 9362, plan.stop(146)
    assert_equal 12_000, plan.stop(9362)
    assert_equal 12_000, Plan.new(ids, nil).stop(0)
  end

  def test_periodic
    ENV['CITRI_CHECKPOINTS'] = '16k'
    plan = Plan.new(Array.new(33_000, 1), 146)
    assert_equal 146, plan.stop(0)
    assert_equal 16_530, plan.stop(146)
    assert_equal 33_000, plan.stop(16_530)
  end
end
