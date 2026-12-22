# CPU-only tests. Replace the native vision entry points before constructing Images.
require 'minitest/autorun'
require 'minitest/mock'
require 'tmpdir'
require_relative 'vision'

class VisionTest < Minitest::Test
  Engine = Citri::Engine::MuseGlimmer15::RX7900XTX

  def test_projector_selection
    Dir.mktmpdir do |dir|
      model = File.join(dir, 'model.gguf')
      env = {'CITRI_VISION_GPU'=>'0'}
      refute VisionConfig.configure(model, env)[:vision]
      refute env.key?('CITRI_VISION_GPU')
      assert_raises(ArgumentError) { VisionConfig.configure(model, {'VISION'=>'gpu'}) }
      assert_raises(ArgumentError) { VisionConfig.configure(model, {'MMPROJ'=>'missing.gguf'}) }
      assert_raises(ArgumentError) { VisionConfig.configure(model, {'VISION'=>'typo'}) }
      q8 = File.join(dir, 'mmproj-Muse-Glimmer-1.5-30B-Q8_0.gguf')
      bf = q8.sub('Q8_0','BF16')
      [bf,q8].each { |f| File.write(f, 'test') }
      meta = {'clip.vision.projector_type'=>'muse-glimmer-1.5','clip.vision.projection_dim'=>6656}
      Engine::GGUF.stub(:new, Struct.new(:metadata).new(meta)) do
        assert_equal q8, VisionConfig.configure(model, env)[:mmproj]
        assert_equal '1', env['CITRI_VISION_GPU']
        env.update('VISION'=>'cpu','MMPROJ'=>bf)
        assert_equal bf, VisionConfig.configure(model, env)[:mmproj]
        refute env.key?('CITRI_VISION_GPU')
        env['VISION']='off'
        refute VisionConfig.configure(model, env)[:vision]
        meta['clip.vision.projection_dim']=1
        assert_raises(ArgumentError) { VisionConfig.configure(model, {}) }
      end
    end
  end

  def test_gpu_workspace_and_cache
    saved = ENV['CITRI_VISION_GPU']
    ENV['CITRI_VISION_GPU']='1'
    events = []
    cache = Object.new
    cache.define_singleton_method(:release_prefill_for_vision) do
      raise 'not serialized' unless Citri::OpenAI::SLOT.owned?
      events << :release
    end
    open_encoder = ->(*) { events << :open; :handle }
    encode = ->(_, bytes) {
      events << :encode
      raise ArgumentError if bytes == 'bad'
      ["\0"*8, [0,0,0].pack('L*'), 1]
    }
    Engine::Vision.stub(:native_open, open_encoder) do
      Engine::Vision.stub(:encode, encode) do
        Engine::Vision.stub(:close, ->(_) { events << :close }) do
          images = Engine::Images.new('mock', nil, 2)
          images.prompt_cache = cache
          assert_empty events
          assert_equal [-1], images.ids('test')
          assert_equal [-1], images.ids('test')
          assert_equal [:release,:open,:encode,:close], events
          assert_raises(ArgumentError) { images.ids('bad') }
          assert_equal :close, events.last
          refute Citri::OpenAI::SLOT.locked?
        end
      end
    end
  ensure
    ENV['CITRI_VISION_GPU']=saved
  end
end
