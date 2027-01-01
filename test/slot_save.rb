require 'minitest/autorun'
require 'tmpdir'
require 'timeout'
require 'citri/prompt_cache'
require_relative '../server/slot_save'
require_relative '../server/request_stats'

class SlotSaveTest < Minitest::Test
  # Two device slots, with independently identifiable KV and snapshot data.
  class Target
    attr_reader :current
    def initialize
      @rows = [[], []]
      @current = 0
    end

    def use(slot) = @current = slot
    def tokens(slot:) = @rows.fetch(slot)
    def position(slot:) = tokens(slot: slot).size
    def state_bytes = 256
    def kv_bytes(n) = n * 4
    def snapshot(slot:)
      use(slot)
      [['s' * state_bytes], tokens(slot: slot).last]
    end

    def rewind(n, snapshot, slot:)
      use(slot)
      rows = tokens(slot: slot)
      rows.slice!(n..)
      raise 'wrong snapshot' if n.positive? && snapshot.last != rows.last
    end

    def transfer_kv(to, file, stored = nil, from: 0, slot:)
      use(slot)
      kv = tokens(slot: slot)[from...to].pack('l<*')
      if stored
        data = file.is_a?(Array) ? file.join : file.pread(kv_bytes(to), 0)
        raise 'wrong KV size' unless data.size == kv_bytes(to-from)
      else
        file << kv
      end
    end
  end

  class Cache < Citri::PromptCache
    attr_reader :started, :slots, :slot
    def initialize
      super(200_000, ram_mib: 1)
      @slots = @target = Target.new
      @started = Queue.new
      @gpu.define_singleton_method(:clock) { @test_clock || 0.0 }
      @gpu.define_singleton_method(:advance) { @test_clock = 2.0 }
    end

    def resident_sessions = 2
    def fingerprint = 'fixture'
    def bind(*, slot:) = @slots.use(slot)
    def prefill_segment(ids, pos, stop, _, slot:) = tokens_in(slot).concat(ids[pos...stop])

    def decode(ids, *, slot:)
      if ids.size == 100
        @started << true
        Thread.pass until @gpu.wanted?
        @gpu.advance
        slot = yield_generation
      end
      tokens_in(slot) << ids.last
    end

    def run(ids)
      generate(ids, 1, sampling: nil, seed: 1, reuse: true, system_end: 3)
    end
  end

  def setup
    @cache = Cache.new
    @dir = Dir.mktmpdir
    @file = File.join(@dir, 'session')
  end

  def teardown
    @cache.close
    FileUtils.remove_entry(@dir)
  end

  def saved
    File.open(@file, 'rb') { |io| Citri::SessionFile.read(io) }
  end

  def test_compact_preserves_live_prompt_system_and_image_and_leaves_ram_intact
    ids = [1,2,3,4,5,6,7,8,-1,-2,9,10]
    [5, 8, 10, 12].each { |n| @cache.run(ids.first(n)) }
    _, full = @cache.save_session(@file)
    original = saved['checkpoints'].map(&:first)
    AdaptiveSlotSave.install(@cache, 'compact')
    _, small = @cache.save_session(@file)
    assert_operator small, :<, full
    assert_equal [3,8,11,12], saved['checkpoints'].map(&:first)
    assert_includes original, 5
    @cache.run(ids.first(5) + [66])
    assert_equal 5, @cache.cached_tokens
    other = Cache.new
    other.restore_session(@file)
    other.run(ids.first(11) + [88])
    assert_equal 11, other.cached_tokens
  ensure
    other&.close
  end

  def test_adaptive_spreads_existing_points_and_restores_after_an_edit
    ids = Array.new(138_745, 1)
    [55_598, 71_575, 102_423, 115_016, 127_491, 132_344, 135_305, 138_269, 138_745].each do |n|
      @cache.generate(ids.first(n), 1, sampling: nil, seed: 1, reuse: true, system_end: 14_893)
    end
    @cache.extend(AdaptiveRequestStats::Cache)
    events = []
    @cache.slot_logger = ->(e) { events << e }
    %w[full compact adaptive].each do |mode|
      AdaptiveSlotSave.install(@cache, mode)
      @cache.save_session(@file)
      event = events.last
      assert_equal mode, event[:save_mode]
      assert_equal saved['checkpoints'].map(&:first), event[:saved_positions]
      assert_equal events.first[:saved_positions], event[:available_positions]
      assert_equal event[:checkpoints_saved], event[:saved_positions].size
      assert_equal event[:checkpoints_available], event[:available_positions].size
    end
    assert_equal [14_893, 138_744, 138_745], events[1][:saved_positions]
    assert_equal [14_893, 71_575, 102_423, 138_744, 138_745], events[2][:saved_positions]
    other = Cache.new
    other.restore_session(@file)
    other.run(ids.first(101_522) + [2, 3])
    assert_equal 71_575, other.cached_tokens
  ensure
    other&.close
  end

  def test_adaptive_spacing_threshold_and_missing_prompt_end
    AdaptiveSlotSave.install(@cache, 'adaptive')
    tokens = Array.new(32_771, 1)
    block = Struct.new(:system).new(false)
    points = {3 => block, 16_386 => block, 16_387 => block}
    select = -> { @cache.send(:checkpoints_for_save, points, tokens, 16_388).keys.sort }
    assert_equal [3, 16_387], select.call
    points.delete(16_387)
    assert_equal [3], select.call
    points.clear
    assert_empty select.call
  end

  def overlap(next_ids)
    Timeout.timeout(5) do
      long = Thread.new { generate('cold', [9]*100) }
      @cache.started.pop
      generate('continued', next_ids)
      long.value
    ensure
      long&.kill&.join
    end
  end

  def generate(id, ids)
    return @cache.run(ids) unless @events

    AdaptiveRequestStats.collect(AdaptiveRequestStats::Trace.new(id)) { @cache.run(ids) }
  end

  def test_overlapping_continuation_with_and_without_logging
    [false, true].each do |logging|
      @cache.close
      @cache = Cache.new
      AdaptiveSlotSave.install(@cache, 'adaptive')
      if logging
        @events = []
        @cache.extend(AdaptiveRequestStats::Cache)
        @cache.slot_logger = ->(e) { @events << e }
      end
      generate('initial', [1]*12)
      ids = [1]*12 + [2,3]
      overlap(ids)
      assert_equal 1, @cache.slot
      assert_raises(Errno::ENOENT) { @cache.save_session(File.join(@dir,'missing','file')) }
      assert_equal 1, @cache.slots.current
      @cache.save_session(@file)
      assert_equal ids, saved['tokens']
      assert_equal ids.pack('l<*'), File.binread(@file, ids.size*4)
      assert_equal 13, saved['prompt_end']
      assert_equal 1, @cache.slot
      assert_equal 1, @cache.slots.current
      if logging
        event = @events.last
        assert_equal saved['checkpoints'].map(&:first), event[:saved_positions]
        assert_includes event[:available_positions], 12
        assert_equal 'continued', event[:request_id]
        assert_equal 'adaptive', event[:save_mode]
        assert_equal [1, 0], event.values_at(:active_slot, :slot)
        assert_operator event[:checkpoints_available], :>, event[:checkpoints_saved]
      end
      restored = Cache.new
      restored.restore_session(@file)
      restored.run(ids + [7,8])
      assert_equal ids.size, restored.cached_tokens
      restored.close
      generate('new', [7]*15)
      @cache.save_session(@file)
      assert_equal [7]*15, saved['tokens']
    end
  end

  def test_system_only_reuse_does_not_redirect
    AdaptiveSlotSave.install(@cache, 'adaptive')
    @cache.run([1]*12)
    overlap([1]*3 + [2]*8)
    @cache.save_session(@file)
    assert_equal [9]*100, saved['tokens']
  end

  def test_compact_never_redirects
    AdaptiveSlotSave.install(@cache, 'compact')
    @cache.run([1]*12)
    overlap([1]*16)
    @cache.save_session(@file)
    assert_equal [9]*100, saved['tokens']
  end
end
