class Citri::Engine::MuseGlimmer15::RX7900XTX
  # Cache only complete ordinary pieces after Chat has split special tokens.
  # Never splice BPE IDs at an arbitrary common prefix.
  class PieceCache
    LIMIT = 4 * 1024 * 1024
    def initialize
      @entries = {}
      @bytes = 0
      @lock = Mutex.new
    end

    def fetch(text)
      @lock.synchronize do
        if (entry = @entries.delete(text))
          @entries[entry.first] = entry
          return entry.last.dup
        end
        ids = yield
        cost = text.bytesize + 8 * ids.size + 128
        if cost <= LIMIT
          while @bytes + cost > LIMIT
            _, (_, old_cost, _) = @entries.shift
            @bytes -= old_cost
          end
          # A byteslice may retain the entire conversation as its backing store.
          key = String.new(capacity: text.bytesize, encoding: text.encoding)
          key.concat(text).freeze
          @entries[key] = [key, cost, ids.dup.freeze]
          @bytes += cost
        end
        ids
      end
    end
  end

  module CachedTokens
    def tokens(vocab, text, parse = true, add = true)
      return super unless parse == false && add == false && text.is_a?(String) && text.bytesize.between?(64, 524288)
      cache = vocab.instance_variable_get(:@citri_pieces)
      return super unless cache
      cache.fetch(text) { super }
    end

    def open(path)
      super.tap { |vocab| vocab.instance_variable_set(:@citri_pieces, PieceCache.new) }
    end

    def close(vocab)
      vocab.instance_variable_set(:@citri_pieces, nil)
      super
    end
  end
end
