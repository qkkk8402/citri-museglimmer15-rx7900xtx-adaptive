class Citri::Engine::MuseGlimmer15::RX7900XTX
  module ControlVector
    FILE = 'Muse-Glimmer-1.5-30B-refusal-direction.gguf'

    def self.install(args, directory)
      # Explicit options always take precedence over the environment.
      from_env = args.empty?
      first, last = 1, 51
      if from_env
        path = ENV['CITRI_CVEC']
        return if path.nil? || path.empty?
        scale = Float(ENV.fetch('CITRI_CVEC_SCALE', '1.0'))
        mode = 'project'
      else
        path, scale = File.join(directory, FILE), 1.0
        mode = nil
      end
      until args.empty?
        case flag = args.shift
        when '--cvec-mode' then mode = args.shift
        when '--control-vector' then path = args.shift or raise ArgumentError, "missing vector path"
        when '--control-vector-scaled'
          path, scale = args.shift.to_s.split(':', 2)
          scale = Float(scale)
        when '--control-vector-layer-range'
          first, last = Integer(args.shift), Integer(args.shift)
        else raise ArgumentError, "unknown option #{flag}"
        end
      end
      raise 'expected --cvec-mode project' unless mode == 'project'
      raise 'expected layers 1..51' unless 1 <= first && first <= last && last <= 51
      raise 'invalid scale' unless [scale].pack('e').unpack1('e').finite?
      return if scale.zero?
      gguf = GGUF.new(path)
      if from_env
        # Converted GGUFs may contain only selected directions, including layer 0.
        layers = gguf.tensors.keys.filter_map { |key| Integer($1, 10) if /\Adirection\.(\d+)\z/ =~ key }.sort
        raise 'no direction tensors' if layers.empty?
        raise 'expected layers 0..51' unless layers.last <= 51
      else
        raise 'expected controlvector GGUF' unless gguf.metadata['general.architecture'] == 'controlvector'
        layers = first..last
      end
      vectors = {}
      File.open(path, 'rb') do |io|
        layers.each do |layer|
          t = gguf.tensors.fetch("direction.#{layer}")
          raise "invalid #{t.name}" unless t.type == 'F32' && t.dims == [6656]
          data = io.pread(6656*4, t.offset)
          raise "invalid #{t.name}" unless data.bytesize == 6656*4 && data.unpack('e*').all?(&:finite?)
          # The shader reads the trailing scale as a 32-bit float word.
          vectors[layer] = data + [scale].pack('e')
        end
      end
      %w[project project_prompt].each do |name|
        raise 'Run bash build-cvec.sh first' unless File.size?(shader(name))
      end
      raise 'Run bash build-cvec.sh first' unless File.size?(shader('muse_norm_scalar_project'))
      @vectors = vectors
      MuseGlimmer.prepend(self)
      warn "Control vector project #{path} scale=#{scale} layers=#{layers.first}..#{layers.last} (#{vectors.size} directions)"
    end

    def self.shader(name) = File.join(__dir__, 'build/optimized', "#{name}.spv")
    def self.vector(layer) = @vectors[layer]

    private

    def target_graph? = !(defined?(MuseDrafter) && is_a?(MuseDrafter))

    def shader_path(name)
      return super unless target_graph?
      return ControlVector.shader('muse_norm_scalar_project') if name == 'muse_norm_scalar'
      return ControlVector.shader('project') if name == 'decode_muse'
      return ControlVector.shader('project_prompt') if name == 'decode_muse_prompt'
      super
    end

    # An aligned row of width floats followed by its fp32 scale, once per
    # layer in this graph's arena. Padding to four words keeps the 16-byte
    # alignment of every following allocation unchanged.
    def control_offset(layer)
      data = ControlVector.vector(layer)
      return unless data
      (@control_offsets ||= {})[layer] ||= begin
        reserve((-@words) & 3)
        offset = reserve((@emb + 1 + 3) & ~3)
        (@directions ||= {})[offset] = data
        offset
      end
    end

    # Attach the vector of the layer whose FFN branch is consumed by this
    # input_norm; the fused muse_norm_scalar projects it before quantizing
    # the next attention input.
    def input_norm(x, branch, name)
      before = @norm_units.size
      h, y = super
      if target_graph? && name == 'attn_norm' && branch && (offset = control_offset(@layer - 1))
        raise 'expected fused norm unit for control vector' unless @norm_units.size > before
        record_control_unit(offset)
      end
      [h, y]
    end

    # Group boundaries materialize the FFN branch here; apply that layer's
    # vector inside the same fused norm dispatch.
    def add_normalized(residual, branch)
      before = @norm_units.size
      y = super
      if target_graph? && (offset = control_offset(@layer))
        if @norm_units.size > before
          if ENV['CITRI_NORM_ADD'] == '0'
            @norm_units.pop
            record(0, 1, 43, y, offset, @emb)
          else
            record_control_unit(offset)
          end
        else
          record(0, 1, 43, y, offset, @emb)
        end
      end
      y
    end

    def record_control_unit(offset)
      branch_weight = @norm_units.last[3][1]
      (@control_units ||= {})[branch_weight] = offset
    end

    # Add the control offset after the upstream fields, including packed Q8.
    def fuse_norm_units(ops, resolve = nil, rows: 1)
      fused = super
      return fused unless @control_units && !fused.equal?(ops)
      kernel = @prompt_kernels.fetch(['muse_norm_scalar', nil, nil])
      fused.map do |op|
        if rows == 1 && op[0] == kernel
          params = op[2]
          offset = @control_units[params[1]]
          next [kernel, op[1], params.dup.tap { |p| p[14] = offset }] if offset
        elsif rows > 1 && op[0] == :direct && op[2][0] == kernel
          params = op[2][1].unpack('L16')
          if (offset = @control_units[params[1]])
            params[14] = offset
            next [:direct, nil, [kernel, params.pack('L16'), *op[2].drop(2)]]
          end
        end
        op
      end
    end

    def token_fields(op) = op == 43 ? [1] : super

    def upload_extra_parameters(arena)
      super
      @directions&.each { |offset,data| arena[offset*4,data.bytesize] = data }
    end
  end
end
