# Loaded only via RUBYOPT in the benchmark server.
require 'citri/engine/museglimmer15/rx7900xtx'
require_relative '../xtx'

class Citri::Engine::MuseGlimmer15::RX7900XTX
  # 0.4.1 reports draft counts through OpenAI timings, but no longer logs
  # the number of rounds or per-round times. Keep this out of the server.
  module BenchmarkRounds
    def decode(...)
      super.tap do |rounds, emitted, proposed, accepted, elapsed|
        next if rounds.zero?
        warn format('bench-decode-stats: %d rounds, %d emitted, %d/%d accepted, draft %.4f ms/round, verify %.4f ms/round',
                    rounds, emitted, accepted, proposed, elapsed[:draft]*1000/rounds, elapsed[:verify_run]*1000/rounds)
      end
    end
  end
  MuseDFlash.singleton_class.prepend(BenchmarkRounds)

  case ENV.fetch('BENCH_ROUTE')
  when 'normal'
  when 'stride'
    module GenericStride
      def shader_path(name)
        if !workspace_bytes && %w[muse_verify_rows8 muse_verify_rows_swiglu8].include?(name)
          return File.join(__dir__, '../build/bench', "#{name}.spv")
        end
        super
      end
    end
    Graph.prepend(GenericStride)
  else
    raise 'unsupported benchmark route (see bench/README.md)'
  end
end
