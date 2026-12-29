require 'minitest/autorun'
require 'citri/open_ai'
require 'citri/local_client'
require_relative '../server/engine_identity'

class EngineIdentityTest < Minitest::Test
  class Provider
    include Citri::OpenAI

    def model_id = 'muse-glimmer-1.5-30b'
    def default_seed = 1
    def max_output_tokens = 16
    def context_size = 512
    def parallel = 1
    def properties = {provider_test: true}
    def prepare(_) = Struct.new(:prompt_tokens).new(1)

    def complete(_prepared, _request, _limit, timings)
      timings.start_prompt(1, 0)
      timings.finish_prompt
      timings.record_token
      yield :content, 'Hi'
      'stop'
    end
  end

  class Engine < Provider
    include AdaptiveEngineIdentity
  end

  def setup
    @app = Engine.new
    @client = Citri::LocalClient.new(@app)
    @props = JSON.parse(Rack::MockRequest.new(@app).get('/props').body)
  end

  def test_properties_include_the_built_engine_version
    assert_match(/\A\d+\.\d+\.\d+/, @props.fetch('engine_version'))
    assert_equal "citri/#{@props.fetch('engine_version')}", @props.fetch('engine')
    assert_match(/\A[0-9a-f]{40}\z/, @props.fetch('engine_revision'))
    assert_equal true, @props.fetch('provider_test')
    assert_equal @app.model_id, @props.fetch('model_alias')
  end

  def test_buffered_chat_and_text_keep_the_model_id
    paths.each do |path, input|
      result = @client.post(path, input)
      assert_identity(result)
      choice = result.fetch('choices').fetch(0)
      assert_equal 'Hi', choice['text'] || choice.dig('message', 'content')
    end
  end

  def test_streaming_chat_and_text_include_identity_through_the_usage_chunk
    paths.each do |path, input|
      events = []
      @client.post(path, input.merge(stream: true, stream_options: {include_usage: true})) do |event|
        events << event
        assert_identity(event)
      end
      assert events.any? { |e| e.dig('choices', 0, 'finish_reason') == 'stop' }
      assert_empty events.last.fetch('choices')
      assert_equal 1, events.last.dig('usage', 'completion_tokens')
    end
  end

  private

  def paths
    {
      '/v1/chat/completions' => {messages: [{role: 'user', content: 'Hello'}]},
      '/v1/completions' => {prompt: 'Hello'},
    }
  end

  def assert_identity(response)
    keys = %w[engine engine_version engine_revision]
    keys << 'adaptive_revision' if @props.key?('adaptive_revision')
    keys.each { |key| assert_equal @props.fetch(key), response.fetch(key) }
    assert_equal @app.model_id, response.fetch('model')
  end
end
