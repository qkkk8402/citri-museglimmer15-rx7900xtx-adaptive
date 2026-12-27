# Check both the cached zero-fill path and restoration of a real snapshot.
class Citri::Engine::MuseGlimmer15::RX7900XTX
  arena = Object.new
  writes = []
  arena.define_singleton_method(:[]=) { |offset, size, data| writes << [offset, size, data] }
  ranges = [[1, 3], [5, 2], [8, 3]]
  Compute.write_state(arena, ranges, nil)
  raise 'zero ranges' unless writes == ranges.map { |offset, words| [offset * 4, words * 4, "\0" * (words * 4)] }
  first, last = writes.first.last, writes.last.last
  cached = ENV['CITRI_REUSE_ZEROES'] != '0'
  raise 'zero reuse' unless first.equal?(last) == cached
  raise 'mutable zero cache' if cached && !first.frozen?
  snapshot = ['a' * 12, 'b' * 8, 'c' * 12]
  writes.clear
  Compute.write_state(arena, ranges, snapshot)
  raise 'snapshot restore' unless writes.map(&:last) == snapshot

  narrow, wide = ENV['CITRI_RETUNE_VERIFY'] == '0' ? [19.23, 20.77] : [19.77, 19.97]
  [0, 2048, 59000].each do |pos|
    window = [pos, 2048].min
    raise '8-row cost' unless DFlash2.verify_ms(pos, false) == narrow + 25.4e-6 * pos + 160e-6 * window
    raise '16-row cost' unless DFlash2.verify_ms(pos, true) == wide + 53.8e-6 * pos + 295e-6 * window
  end
end
puts 'Checkpoint restore and verification cost checks passed'
