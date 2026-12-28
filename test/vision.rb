# CPU-only tests. Replace the native vision entry points before constructing Images.
require 'minitest/autorun'
require 'minitest/mock'
require 'tmpdir'
require_relative '../server/vision'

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

  def test_cpu_encoder_uses_existing_handle
    images = Engine::Images.allocate
    images.instance_variable_set(:@cpu, :cpu)
    assert_equal 0, images.gpu_bytes
    assert_equal :cpu, images.send(:encoder)
  end
end
