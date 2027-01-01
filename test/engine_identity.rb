require 'minitest/autorun'
require 'citri/open_ai'
require 'citri/local_client'
require_relative '../server/engine_identity'
require_relative '../server/dflash_stats'
require 'tmpdir'

class EngineIdentityTest < Minitest::Test
  class Provider
    include Citri::OpenAI

    def model_id = 'muse-glimmer-1.5-30b'
    def default_seed = 1
    def max_output_tokens = 16
    def context_size = 512
    def parallel = 1
    def properties = {provider_test: true}
    Sampler = Struct.new(:temperature, :reasoning_temperature, :top_k, :top_p, :min_p,
                         :presence_penalty, :repetition_penalty)
    Prepared = Struct.new(:prompt_tokens, :sampling)

    def prepare(request)
      sampler = Sampler.new(request.sampling.fetch(:temperature, 1.0), nil, 64, 0.95, 0, 0, 1)
      Prepared.new(1, sampler)
    end

    def close = nil

    def complete(_prepared, _request, _limit, timings)
      timings.start_prompt(1, 0)
      timings.finish_prompt
      if timings.respond_to?(:dflash_stats)
        stats = timings.dflash_stats
        stats.elapsed = {draft: 0.001, verify_run: 0.002}
        stats.record(:dflash2, 15, 3, true)
        stats.record(:context_ngram, 7, 5, true)
        stats.record(nil, 0, 0, nil)
      end
      timings.record_token
      yield :content, 'Hi'
      'stop'
    end
  end

  class Engine < Provider
    include AdaptiveEngineIdentity
  end

  def setup
    env = ENV.to_h
    begin
      ENV.update('CITRI_OPT_IN_STATUS' => 'new-patch=1 old-patch=0', 'MODE' => 'adaptive',
                 'CITRI_TREE_LIMIT8' => '1', 'CITRI_MUSE_VERIFY_ROWS' => '0', 'CITRI_XTX_POLL' => '0')
      @app = Engine.new(response_info: 'full', cvec_settings: {mode: 'project', scale: 0.5, layers: [2, 5]})
    ensure
      ENV.replace(env)
    end
    @client = Citri::LocalClient.new(@app)
    @props = JSON.parse(Rack::MockRequest.new(@app).get('/props').body)
  end

  def test_properties_include_the_built_engine_version
    assert_match(/\A\d+\.\d+\.\d+/, @props.fetch('engine_version'))
    assert_equal "citri/#{@props.fetch('engine_version')}", @props.fetch('engine')
    assert_match(/\A[0-9a-f]{40}\z/, @props.fetch('engine_revision'))
    assert_equal true, @props.fetch('provider_test')
    assert_equal @app.model_id, @props.fetch('model_alias')
    assert_equal(
      {'opt_in' => {'new-patch' => true, 'old-patch' => false}, 'cvec' => true,
       'verification_mode' => 'fixed8', 'verify_rows' => false, 'gpu_wait' => 'blocking', 'parallel' => 1},
      @props.fetch('engine_options')
    )
    assert_equal({'mode' => 'project', 'scale' => 0.5, 'layers' => [2, 5]}, @props.fetch('cvec'))
  end

  def test_default_settings
    expected = {opt_in: {}, cvec: false, verification_mode: 'adaptive', verify_rows: true, gpu_wait: 'auto'}
    assert_equal expected, AdaptiveEngineOptions.snapshot(cvec_enabled: false, env: {})
    assert AdaptiveEngineOptions.fixed_verification?('MODE' => 'fixed')
  end

  def test_default_and_minimal_responses
    {'standard' => Engine.new, 'minimal' => Engine.new(response_info: 'minimal')}.each do |mode, app|
      props = JSON.parse(Rack::MockRequest.new(app).get('/props').body)
      assert_equal mode, props.fetch('engine_settings').fetch('response_info')
      client = Citri::LocalClient.new(app)
      paths.each do |path, input|
        replies = [client.post(path, input)]
        client.post(path, input.merge(stream: true, stream_options: {include_usage: true})) { |e| replies << e }
        replies.each do |reply|
          assert_equal props.fetch('model_alias'), reply['model']
          refute reply.key?('engine_settings')
          refute reply.key?('generation_settings')
          %w[engine engine_version engine_revision adaptive_revision engine_options].each do |key|
            assert_equal mode == 'standard' && props.key?(key), reply.key?(key)
          end
        end
        assert_equal 1, replies.last.dig('usage', 'completion_tokens')
        assert_equal 1, replies.last.dig('timings', 'predicted_n')
      end
    end
  end

  def test_minimal_preserves_explicit_draft_stats_and_log_metadata
    Dir.mktmpdir do |dir|
      file = File.join(dir, 'minimal.jsonl')
      app = Engine.new(response_info: 'minimal')
      AdaptiveDFlashStats.install(app, 'CITRI_DFLASH_STATS'=>'1', 'CITRI_DFLASH_STATS_LOG'=>file)
      reply = Citri::LocalClient.new(app).post('/v1/completions', prompt: 'test')
      app.close
      refute reply.key?('engine_options')
      assert_equal 3, reply.dig('timings', 'speculative', 'rounds')
      assert_equal 1, JSON.parse(File.read(file)).dig('engine_options', 'parallel')
    end
  end

  def test_buffered_chat_and_text_keep_the_model_id
    paths.each do |path, input|
      result = @client.post(path, input)
      assert_identity(result)
      assert_equal @props.fetch('engine_settings'), result.fetch('engine_settings')
      assert_equal 512, result.dig('engine_settings', 'context_size')
      assert_equal 0.5, result.dig('engine_settings', 'cvec', 'scale')
      assert_equal 16, result.dig('generation_settings', 'max_tokens')
      assert_equal 64, result.dig('generation_settings', 'sampling', 'top_k')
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
      assert events[0...-2].none? { |e| e.key?('engine_settings') || e.key?('generation_settings') }
      assert_equal @props.fetch('engine_settings'), events[-2].fetch('engine_settings')
      assert_equal events[-2].fetch('generation_settings'), events.last.fetch('generation_settings')
      assert_empty events.last.fetch('choices')
      assert_equal 1, events.last.dig('usage', 'completion_tokens')
    end
  end

  def test_settings_show_resolved_values_and_do_not_leak_between_requests
    input = paths.fetch('/v1/chat/completions')
    events = []
    @client.post('/v1/chat/completions', input.merge(stream: true, max_tokens: 800, cache_prompt: false,
                  temperature: 0, seed: 42, reasoning_effort: 'low',
                  chat_template_kwargs: {reasoning_effort: 'high', custom: 'PRIVATE'})) { |e| events << e }
    settings = events.last.fetch('generation_settings')
    assert_equal 511, settings['max_tokens']
    assert_equal 42, settings['seed']
    assert_equal false, settings['cache_prompt']
    assert_equal 0, settings.dig('sampling', 'temperature')
    assert_equal 'low', settings['reasoning_effort']
    refute_includes settings.to_json, 'PRIVATE'
    next_reply = @client.post('/v1/completions', prompt: 'text')
    assert_equal 1, next_reply.dig('generation_settings', 'seed')
    assert_equal 1.0, next_reply.dig('generation_settings', 'sampling', 'temperature')
    refute next_reply.fetch('generation_settings').key?('reasoning_effort')
    assert_nil Thread.current[:citri_response_settings]
  end

  def test_diagnostics_are_server_only_even_when_draft_stats_are_public
    Dir.mktmpdir do |dir|
      file = File.join(dir, 'combined.jsonl')
      AdaptiveDFlashStats.install(@app, 'CITRI_CACHE_STATS'=>'1', 'CITRI_DFLASH_STATS'=>'1',
                                        'CITRI_DFLASH_STATS_LOG'=>file)
      reply = @client.post('/v1/completions', prompt: 'secret', temperature: 0)
      @app.close
      row = JSON.parse(File.read(file))
      assert_equal 2, row['schema']
      assert_equal 'detailed', reply.dig('engine_settings', 'stats_log')
      assert_equal true, reply.dig('engine_settings', 'dflash_stats')
      refute_includes reply.to_json, file
      assert_equal 3, reply.dig('timings','speculative','rounds')
      assert_equal reply['timings'], row['timings']
      assert_operator row.dig('phases','total_ms'), :>=, row.dig('phases','first_token_ms')
      refute_match(/instance_id|first_token_ms|previous_id/, reply.to_json)
      refute_match(/secret|\bHi\b/, File.read(file))
    end
  end

  def test_dflash_stats_output_modes
    Dir.mktmpdir do |dir|
      [false, true].product([false, true]).each do |api, log|
        file = File.join(dir, "#{api}-#{log}.jsonl")
        engine = Engine.new
        AdaptiveDFlashStats.install(engine, 'CITRI_DFLASH_STATS' => api ? '1' : '0',
                                            'CITRI_DFLASH_STATS_LOG' => log ? file : nil)
        client = Citri::LocalClient.new(engine)
        responses = paths.map do |path, input|
          events = []
          client.post(path, input.merge(temperature: 0, stream: true, timings_per_token: true,
                                        stream_options: {include_usage: true})) { |e| events << e }
          assert events[0...-2].none? { |e| e.dig('timings', 'speculative') }
          assert_equal events[-2]['timings'], events.last['timings']
          [events.last, client.post(path, input.merge(temperature: 0))]
        end.flatten
        engine.close
        assert_equal log, File.exist?(file)
        if log
          refute_match(/Hello|\bHi\b/, File.read(file))
          records = File.readlines(file).map { |line| JSON.parse(line) }
          assert_equal responses.map { |r| r['id'] }, records.map { |r| r['id'] }
        end
        responses.each_with_index do |reply, i|
          stats = reply.dig('timings', 'speculative')
          assert_equal api, !stats.nil?
          assert_equal stats, records[i].dig('timings', 'speculative') if api && log
          stats ||= records[i].dig('timings', 'speculative') if log
          next unless api || log

          assert_equal 3, stats['rounds']
          assert_equal 1, stats['anchor_only']
          assert_equal({'1'=>1, '8'=>1, '16'=>1}, stats['verify_widths'])
          assert_equal 2, stats.dig('context_ngram', 'matches')
          assert_equal 1, stats.dig('context_ngram', 'deferred')
          assert_equal 1, stats.dig('dflash2', 'accepted_histogram', 3)
          assert_equal 5, stats.dig('context_ngram', 'accepted')
          assert_equal 2.0, stats['verify_ms']
          assert_equal 0, stats.dig('sampling', 'temperature')
        end
      end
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
    keys = %w[engine engine_version engine_revision engine_options]
    keys << 'adaptive_revision' if @props.key?('adaptive_revision')
    keys.each { |key| assert_equal @props.fetch(key), response.fetch(key) }
    assert_equal @app.model_id, response.fetch('model')
    refute response.key?('cvec')
  end
end
