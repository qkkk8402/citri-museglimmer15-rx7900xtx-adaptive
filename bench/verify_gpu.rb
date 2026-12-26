# Loaded only by bench/verify_gpu.py. Read after the synchronized verifier run.
require 'json'
require_relative 'routes'

class Citri::Engine::MuseGlimmer15::RX7900XTX
  module DispatchTrace
    def trace_width(ctx, width, index, stream)
      dispatches = @verify.fetch(width).last
      @traced ||= {}
      unless @traced[width]
        weights = @weights.values.to_h { |offset, t, _| [offset, [t.name, t.type]] }
        labels = dispatches.map do |kernel, data, *_|
          kernel = @workspace_sources.fetch(kernel, kernel) if @workspace_sources
          shader = @prompt_kernels.key(kernel)&.first
          shader ||= @variants.key(kernel) ? 'tile_matvec' : "op_#{kernel}"
          matrices = []
          if shader.match?(/\A(muse_verify_|muse_rows|qwen4_verify_partial|tile_prompt|tile_matvec)/)
            matrices = data.unpack('L16')[4, 2].reject(&:zero?).map { |o| weights.fetch(o) }
          end
          [shader, matrices]
        end
        stream.puts JSON.generate(labels: labels, group: index, width: width)
        @traced[width] = true
      end
      buf = "\0" * (16 * dispatches.size)
      n = Compute.last_ticks(ctx, buf, dispatches.size)
      raise "width #{width}: #{n} timestamps for #{dispatches.size} dispatches" unless n == dispatches.size
      buf.unpack('d*')
    end
  end
  MuseVerifierGraph.include(DispatchTrace)

  module VerifyTrace
    def verify(ids, **kwargs)
      result = super
      if File.exist?(ENV.fetch('TRACE_ENABLE'))
        @trace ||= File.open(ENV.fetch('TRACE_FILE'), 'w').tap { |f| f.sync = true }
        width = ids.size > 8 ? 16 : ids.size
        groups = []
        if width > 1
          @active.each_with_index do |(g, ctx, _), index|
            groups << g.trace_width(ctx, width, index, @trace)
          end
        end
        @trace.puts JSON.generate(width: width, ticks: groups)
      end
      result
    end
  end
  MuseVerifier.prepend(VerifyTrace)
end
