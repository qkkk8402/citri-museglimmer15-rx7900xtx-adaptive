# General Q4_K / Q5_K / Q6_K lossless 16-row strip layout and INT8 WMMA /
# multi-row shaders, kept outside the upstream Citri engine via Module#prepend.
class Citri::Engine::MuseGlimmer15::RX7900XTX
  module KStrips
    OPTIMIZED_DIR = File.expand_path('../build/optimized', __dir__)
    TYPES = %w[Q4_K Q5_K Q6_K].freeze
    FORMAT_OFFSET = 64
    FORMATS = TYPES.map { |type| FORMAT_OFFSET + GGUF::TYPES.index(type) }.freeze
    PROMPT_PROJECTIONS = %w[
      muse_k_matrix_int8 muse_k_matrix_swiglu
      muse_k_verify_int8 muse_k_verify_swiglu
      muse_k_rows2 muse_k_rows4 muse_k_rows8
    ].freeze

    def self.shader(name)
      path = File.join(OPTIMIZED_DIR, "#{name}.spv")
      raise "Missing #{path}. Run bash k_strips/build.sh first" unless File.size?(path)
      path
    end

    def self.native!
      return KStripsNative if defined?(KStripsNative)
      path = File.join(OPTIMIZED_DIR, 'k_strips.so')
      raise "Missing #{path}. Run bash k_strips/build.sh first" unless File.size?(path)
      require path
      KStripsNative
    end

    module WeightsExtension
      def load(io, tensor, dest, expand, tile_words: nil)
        return super unless tile_words == :k_strips
        io.seek(tensor.offset)
        cols = tensor.dims.first
        rows = tensor.dims.drop(1).reduce(1, :*)
        stride = row_size(tensor)
        chunk = [16, (4 * 1024**2 / cols) / 16 * 16].max
        chunk = [chunk, rows].min if rows.positive?
        type = GGUF::TYPES.index(tensor.type)
        native = KStrips.native!
        buffer = String.new(encoding: Encoding::BINARY)
        packed = "\0".b * (chunk * stride)
        (0...rows).step(chunk) do |start|
          count = [chunk, rows - start].min
          data = read_exact(io, count * stride, buffer)
          status = native.pack(type, data, packed, cols, count)
          raise "invalid k_strips for #{tensor.name}" unless status.zero?
          dest[start * stride, count * stride] = packed
        end
      end
    end

    module GraphExtension
      def k_strips_used? = !!@k_strips_used

      private

      def k_strip_format?(fmt) = KStrips::FORMATS.include?(fmt)

      # Whether a non-recoded Q4_K / Q5_K / Q6_K matrix is stored as 16-row strips.
      def k_strips?(t)
        return false if ENV['CITRI_K_STRIPS'] == '0' || strips?(t)
        return false unless KStrips::TYPES.include?(t.type) && (t.dims[0] % 256).zero? && (t.dims[1] % 32).zero?
        if t.name =~ /\A(blk\.\d+\.ffn_)(gate|up)(\.weight)\z/
          mate = weight_model(t).tensors["#{$1}#{$2 == 'gate' ? 'up' : 'gate'}#{$3}"]
          return false if mate && mate.type != t.type
        end
        @k_strips_used = true
      end

      def shader_path(name)
        return KStrips.shader(name) if name.start_with?('muse_k_')
        super
      end

      def weight_layout(tensor) = (!strips?(tensor) && k_strips?(tensor)) ? :k_strips : super

      def projection_format(tensor)
        return KStrips::FORMAT_OFFSET + GGUF::TYPES.index(tensor.type) if !strips?(tensor) && k_strips?(tensor)
        super
      end

      def projection_shader(first, second)
        return super unless k_strip_format?(first)
        raise 'gate and up need the same format' unless [0, first].include?(second)
        second.zero? ? 'muse_k_rows1' : 'muse_k_rows_swiglu1'
      end

      def projection_layout(cols, rows, first, second)
        kernel, groups = super
        [kernel, k_strip_format?(first) ? rows / 32 : groups]
      end

      def variant_loader(shader) = shader.start_with?('muse_k_') ? :add_wave32_variant : super

      def projection_route(first, second, args)
        return super unless k_strip_format?(first)
        raise 'gate and up need the same format' unless [0, first].include?(second)
        return :verify if @batch.between?(2, 16)
        rows = args[9]
        unless (@batch % 128).zero? && (rows % 128).zero?
          raise ArgumentError, "prompt batches must be at most 16 tokens or a multiple of 128, not #{@batch}"
        end
        'muse_k_matrix_int8'
      end

      def swiglu_stats_op(shader, args)
        return super unless shader == 'muse_k_matrix_int8'
        super('muse_matrix_int8', args)
      end

      def schedule_projection(kernel, groups, args)
        first, second = @variants.key(kernel)
        return super unless k_strip_format?(first)
        route = projection_route(first, second, args)
        return super unless route == 'muse_k_matrix_int8'
        rows = args[9]
        matrix = prompt_kernel(route, [first, 0])
        if second.zero?
          @prompt_dispatches << [matrix, args.pack('L16'), rows / 128, @batch / 64]
          @expanded_until = @prompt_dispatches.size
          return
        end
        if (stats_op = swiglu_stats_op(route, args))
          stats = @swiglu_stats.fetch(rows)
          params = args.dup
          params[10], params[11] = stats, @strides.fetch(stats)
          @prompt_dispatches << [prompt_kernel('muse_k_matrix_swiglu', [first, 0]), params.pack('L16'), rows / 64, @batch / 64]
          @expanded_until = @prompt_dispatches.size
          @fused_stats[stats_op[2].object_id] = [stats_op[2][6], stats]
          return
        end
        gate, up = @gate_up_rows.fetch(rows)
        [[gate, args[4]], [up, args[5]]].each do |out, weight|
          params = args.dup
          params[2], params[4], params[5] = out, weight, 0
          @prompt_dispatches << [matrix, params.pack('L16'), rows / 128, @batch / 64]
        end
        @expanded_until = @prompt_dispatches.size
        prompt_op(0, (rows + 63) / 64, [3, gate, up, args[2], rows] + [0] * 11, 0, @batch)
      end

      def schedule_verify_projection(first, second, args)
        return super unless k_strip_format?(first)
        rows = args[9]
        params = args.dup
        params[12] = @batch
        packed = @packed.fetch(args[1], 0)
        rows_kernel = rows_tokens && "muse_k_rows#{'_swiglu' unless second.zero?}#{rows_tokens}"
        rows_groups = rows / 32
        if second.zero?
          params[10] = @peak_of.fetch(args[1], 0)
          if rows_kernel
            @prompt_dispatches << [prompt_kernel(rows_kernel, [first, packed]), params.pack('L16'), rows_groups, 1]
          else
            @prompt_dispatches << [prompt_kernel('muse_k_verify_int8', [first, packed]), params.pack('L16'), rows / 16, 1]
          end
          return
        end
        sequence = prompt_operations
        at = sequence.index { |op| op[2].equal?(args) }
        stats_op = at && sequence[at + 1..].find { |k, _, a| k.is_a?(Integer) && k.zero? && a[1] == args[2] }
        stats_op = nil unless stats_op && stats_op[2][0] == 26 && stats_op[2][2..5].all?(&:zero?)
        raise 'expected the quantization statistics of the SwiGLU output' unless stats_op
        peaks = @verify_peaks.fetch(rows)
        params[10] = peaks
        @prompt_dispatches << [prompt_kernel(rows_kernel || 'muse_k_verify_swiglu', [first, packed]), params.pack('L16'), rows_kernel ? rows_groups : rows / 8, 1]
        @fused_stats[stats_op[2].object_id] = [stats_op[2][6], peaks, :peak]
      end

      def packed_inputs
        return super unless @k_strips_used && @batch.between?(2, 16) && ENV['CITRI_MUSE_PACK'] != '0'
        readers = @dispatches.select { |kernel, _, _| kernel.is_a?(Integer) && kernel >= MuseGlimmer::KERNELS.size }.group_by { |_, _, args| args[1] }
        direct = @dispatches.select { |kernel, _, _| kernel == :direct }.flat_map { |_, _, args| args[1].unpack('L*') }
        readers.select do |qx, ops|
          size = @strides.fetch(qx) * @batch
          direct.none? { |word| word >= qx && word < qx + size } &&
            ops.all? { |kernel, _, args| (key = @variants.key(kernel)) && (key.first == MuseGlimmer::STRIP_FORMAT || k_strip_format?(key.first)) && projection_route(*key, args) == :verify }
        end.transform_values { rows_tokens || 16 }
      end

      def prepare_prompt_workspace
        skip_expanded = @expanded.nil? && (@batch % 128).zero? && @k_strips_used &&
          @weights.each_value.none? { |_, t, _| t.dims.size == 2 && MuseGlimmer::BACKBONE_FORMATS.include?(MuseGlimmer::TILES[t.type]&.first) && !strips?(t) && !k_strips?(t) }
        @expanded = 0 if skip_expanded
        super
      ensure
        @expanded = nil if skip_expanded && @expanded == 0
      end

      def build_prompt_schedule
        super
        return if ENV['CITRI_JOIN_ALL'] == '1' || !@k_strips_used
        @prompt_dispatches.each_cons(2) do |a, b|
          next if a[4]
          na, nb = @prompt_kernels.key(a[0])&.first, @prompt_kernels.key(b[0])&.first
          next unless (KStrips::PROMPT_PROJECTIONS.include?(na) || MuseGlimmer::PROMPT_PROJECTIONS.include?(na)) &&
                      (KStrips::PROMPT_PROJECTIONS.include?(nb) || MuseGlimmer::PROMPT_PROJECTIONS.include?(nb))
          pa, pb = a[1].unpack('L16'), b[1].unpack('L16')
          next unless pa[0, 2] == pb[0, 2] && pa[2] != pb[2] && pa[6].zero? && pb[6].zero?
          next if [pb[0], pb[1], pb[6], pb[7]].include?(pa[2])
          a[4] = true
        end
      end
    end

    module DrafterExtension
      private

      def direct_variant(kernel, formats, params, groups, rows)
        if kernel == 'muse_verify_rows8' && formats && k_strip_format?(formats.first)
          kernel = 'muse_k_rows8'
          groups /= 4
        end
        super(kernel, formats, params, groups, rows)
      end
    end

    module VerifierExtension
      def k_strips? = @active.any? { |g, _, _| g.k_strips_used? }
    end

    module SpeculativeExtension
      def decode(v, *rest, **kwargs, &block)
        prev = Thread.current[:citri_k_strips]
        Thread.current[:citri_k_strips] = v.respond_to?(:k_strips?) && v.k_strips?
        super
      ensure
        Thread.current[:citri_k_strips] = prev
      end
    end

    module DFlash2Extension
      def verify_ms(position, wide, k_strips: Thread.current[:citri_k_strips])
        return super(position, wide) unless k_strips
        base, full, sliding = wide ? [24.78, 69.8e-6, 451e-6] : [23.58, 32.8e-6, 472e-6]
        base + full * position + sliding * [position, DFlash2::WINDOW].min
      end
    end
  end

  Weights.singleton_class.prepend(KStrips::WeightsExtension)
  MuseGlimmer.prepend(KStrips::GraphExtension)
  MuseDrafter.prepend(KStrips::DrafterExtension)
  MuseVerifier.prepend(KStrips::VerifierExtension)
  MuseDFlash.singleton_class.prepend(KStrips::SpeculativeExtension)
  DFlash2.singleton_class.prepend(KStrips::DFlash2Extension)
end
