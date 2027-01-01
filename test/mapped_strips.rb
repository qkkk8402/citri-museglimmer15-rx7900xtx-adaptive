require 'tmpdir'

class Citri::Engine::MuseGlimmer15::RX7900XTX
  Dir.mktmpdir do |dir|
    path = File.join(dir, 'strips')
    tensor = GGUF::Tensor.new('test', [256, 32], 'Q4_K', 32)
    data = ("\0".b * 16 + Random.new(1).bytes(128)) * 32
    File.binwrite(path, 'x' * tensor.offset + data)
    expected = "\0".b * (132 * 32)
    raise 'reference failed' unless Weights.row_strips(data, expected, 256, 32).zero?
    mapped = "\0".b * expected.size
    File.open(path, 'rb') { |io| Weights.load(io, tensor, mapped, false, tile_words: :strips) }
    raise 'mapped strips mismatch' unless mapped == expected
    File.truncate(path, File.size(path) - 1)
    begin
      File.open(path, 'rb') { |io| Weights.load(io, tensor, mapped, false, tile_words: :strips) }
      raise 'accepted a truncated tensor'
    rescue EOFError
    end
  end
end
