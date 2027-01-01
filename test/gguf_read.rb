require 'tmpdir'
require 'citri/engine/museglimmer15/rx7900xtx/gguf'

# The second length straddles the read buffer, and the last string is larger
# than the buffer. The numeric field must still be read at the right offset.
def gguf_string(s) = [s.bytesize].pack('Q<') + s
Dir.mktmpdir do |dir|
  file = File.join(dir, 'metadata.gguf')
  data = 'GGUF' + [3, 0, 2].pack('L<Q<2')
  data << gguf_string('tokens') << [9, 8, 3].pack('L<2Q<')
  data << gguf_string('a' * 65_524) << gguf_string('') << gguf_string('b' * 100_000)
  data << gguf_string('next') << [4, 42].pack('L<2')
  File.binwrite(file, data)
  model = Citri::Engine::MuseGlimmer15::RX7900XTX::GGUF.new(file)
  raise 'metadata offset' unless model.directory_end == data.bytesize
  raise 'metadata mismatch' unless model.metadata == {'tokens' => {array_length: 3}, 'next' => 42}
end
