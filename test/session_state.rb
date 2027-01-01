require 'minitest/autorun'
require 'tmpdir'
require 'citri/session_file'

class SessionStateTest < Minitest::Test
  def round_trip(live, points, **options)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'state')
      Citri::SessionFile.write(path, fingerprint: 'test', tokens: [1, 2, 3], kv: ->(io) { io.write('kv') },
                               live: live, checkpoints: points, **options)
      File.open(path, 'rb') { |file| Citri::SessionFile.read(file) }
    end
  end

  def test_same_last_checkpoint
    state = [[['payload'], :meta]]
    result = round_trip(state, [[3, state]], prompt_end: 2)
    assert_equal 2, result['prompt_end']
    assert result['live_checkpoint']
    assert_same result['live'], result['checkpoints'].last.last
    assert_equal [[3, state]], result['checkpoints']
  end

  def test_other_checkpoints_are_preserved
    state = [[['payload'], :meta]]
    points = [[1, state], [3, [[['different'], :meta]]]]
    result = round_trip(state, points)
    refute result.key?('prompt_end')
    refute result.key?('live_checkpoint')
    assert_equal points, result['checkpoints']
    assert_equal state, result['live']
    assert_empty round_trip(state, [])['checkpoints']
  end

  def test_invalid_prompt_end
    [-1, 4, 1.5, '2'].each do |position|
      assert_raises(ArgumentError) { round_trip([], [], prompt_end: position) }
    end
  end
end
