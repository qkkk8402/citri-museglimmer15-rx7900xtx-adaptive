require 'minitest/autorun'
require 'minitest/mock'
require_relative '../server/dflash_stats'

class DFlashStatsTest < Minitest::Test
  M = Citri::Engine::MuseGlimmer15::RX7900XTX

  # The target always continues with 42. The first draft misses, then
  # ContextNgram can copy the suffix that was scored on the draft round.
  def position = 100
  def verify(ids, parents:) = [42] * ids.size
  def commit(rows) = nil
  def flush_injection = nil
  def inject(*, defer:) = nil
  def after_token(id) = self
  def sample(row, rng) = row

  def decode(limit, capacity, stats)
    output = []
    args = [self, self, nil, 42, limit, capacity, 16, self, nil]
    M::Vocab.stub(:eog?, false) do
      M::DFlash2.stub(:tree, [[41]*7, [nil, *(0..6)], 20.0]) do
        params = {context: [42]*64}
        params[:stats] = stats if stats
        M::MuseDFlash.decode(*args, **params) { |id| output << id }
      end
    end
    output
  end

  def test_decode
    old = ENV['CITRI_CONTEXT_NGRAM']
    ENV['CITRI_CONTEXT_NGRAM'] = '1'
    stats = AdaptiveDFlashStats::Counters.new
    assert_equal decode(5, 128, nil), decode(5, 128, stats)
    result = stats.summary
    assert_equal 2, result[:rounds]
    assert_equal 1, result[:dflash2][:rounds]
    assert_equal 1, result[:context_ngram][:deferred]
    assert_equal 1, result[:context_ngram][:rounds]
    assert_equal 2, result[:context_ngram][:matches]
    assert_equal 0, result[:dflash2][:accepted]
    assert_operator result[:context_ngram][:accepted], :>, 3 # truncated at output limit
    assert_operator result[:verify_ms], :>=, 0
  ensure
    ENV['CITRI_CONTEXT_NGRAM'] = old
  end

  def test_no_round_and_anchor_only
    stats = AdaptiveDFlashStats::Counters.new
    assert_equal [42], decode(1, 128, stats)
    assert_equal 0, stats.summary[:rounds]
    stats = AdaptiveDFlashStats::Counters.new
    assert_equal [42, 42], decode(2, 101, stats)
    assert_equal 1, stats.summary[:anchor_only]
    assert_equal({1=>1}, stats.summary[:verify_widths])
  end
end
