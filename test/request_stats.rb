require 'minitest/autorun'
require 'tmpdir'
require 'timeout'
require 'citri/open_ai'
require 'citri/local_client'
require 'citri/prompt_cache'
require_relative '../server/engine_identity'
require_relative '../server/dflash_stats'

class RequestStatsTest < Minitest::Test
  # Exercise the pinned core's real session selection, parking and checkpoints.
  # Only the target and its computation are stand-ins.
  Target = Struct.new(:tokens) do
    def position = tokens.size
    def state_bytes = 1
    def kv_bytes(n) = n
    def snapshot = [['x'], nil]
    def rewind(n, _) = tokens.slice!(n..)
    def transfer_kv(to, parts, write = nil, from: 0)
      parts << 'x' * (to - from) unless write
    end
  end

  class Cache < Citri::PromptCache
    def fingerprint = "test-cache"
    def bind(*) = @target ||= Target.new([])
    def prefill_segment(ids, pos, stop, _) = @target.tokens.concat(ids[pos...stop])
    def decode(ids, boundary, limit, sampling, seed, timings)
      @target.tokens << ids.last
      timings.finish_prompt
      yield 123
    end
  end

  Prepared = Struct.new(:ids) do
    def prompt_tokens = ids.size
  end

  class Provider
    include Citri::OpenAI
    attr_reader :parallel

    def initialize(budget: 1, parallel: 2, cache: nil)
      @parallel = parallel
      @cache = cache || Cache.new(context_size, ram_mib: budget)
    end
    def prompt_cache = @cache
    def close = @cache.close
    def context_size = 131072
    def model_id = 'test'
    def default_seed = 42
    def max_output_tokens = 32
    def prepare(req)
      data = req.data
      text = req.chat ? data['messages'].last['content'] : data['prompt']
      Prepared.new(text.bytes)
    end
    def complete(prepared, request, limit, timings)
      raise Citri::Cancelled if request.data['cancel']
      @cache.generate(prepared.ids, limit, sampling: nil, seed: 1, reuse: request.reuse,
                      system_end: request.chat ? 3 : nil, timings: timings) do
        timings.record_token
        yield :content, 'SECRET_ANSWER'
      end
      'stop'
    end
  end

  class Engine < Provider
    include AdaptiveEngineIdentity
  end

  def with_log(**options)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'stats.jsonl')
      engine = Engine.new(**options)
      AdaptiveDFlashStats.install(engine, 'CITRI_CACHE_STATS'=>'1', 'CITRI_DFLASH_STATS_LOG'=>path)
      begin
        yield Citri::LocalClient.new(engine), path
      ensure
        engine.close
      end
    end
  end

  def chat(text)
    {messages: [{role: 'tool', content: text}], tools: [{name: 'SECRET_TOOL'}], user: 'SECRET_USER'}
  end

  def test_slot_api_across_engines
    Dir.mktmpdir do |dir|
      engine = Engine.new
      log = File.join(dir, 'stats.jsonl')
      settings = {'CITRI_CACHE_STATS'=>'1', 'CITRI_DFLASH_STATS_LOG'=>log}
      AdaptiveDFlashStats.install(engine, settings)
      request = Rack::MockRequest.new(engine)
      file = {filename: 'session.bin'}
      save = '/slots/0?action=save'
      assert_equal 501, request.post(save, input: file.to_json).status
      engine.slot_save_path = dir
      assert_equal 400, request.post(save, input: {filename: '../outside'}.to_json).status
      client = Citri::LocalClient.new(engine)
      client.post('/v1/chat/completions', chat('example'))
      saved = client.post(save, file)
      assert_equal 0, saved['id_slot']
      assert_equal 'session.bin', saved['filename']
      assert_equal 7, saved['n_saved']
      assert_equal File.size(File.join(dir, 'session.bin')), saved['n_written']
      assert_operator saved.dig('timings', 'save_ms'), :>=, 0
      engine.close
      engine = Engine.new
      AdaptiveDFlashStats.install(engine, settings)
      engine.prompt_cache.bind # Stand in for the device allocation at startup.
      engine.slot_save_path = dir
      restored = Citri::LocalClient.new(engine).post('/slots/0?action=restore', file)
      assert_equal saved['n_saved'], restored['n_restored']
      assert_equal saved['n_written'], restored['n_read']
      assert_operator restored.dig('timings', 'restore_ms'), :>=, 0
      client = Citri::LocalClient.new(engine)
      client.post('/v1/chat/completions', chat('example more'))
      client.post('/v1/chat/completions', chat('example more text'))
      rows = File.readlines(log).map { |line| JSON.parse(line) }
      assert_equal 7, rows[1].dig('cache', 'file_restore', 'reused_n')
      assert_includes rows[1].dig('cache', 'checkpoint_positions'), 3
      refute rows[2]['cache'].key?('file_restore')
      events = File.read(log + '.slots.jsonl')
      refute_match(/session.bin|example|SECRET/, events)
      save, restore = events.lines.map { |line| JSON.parse(line) }
      assert_equal %w[save restore], [save['action'], restore['action']]
      assert_equal rows[0]['id'], save.fetch('request_id')
      assert_equal [7], save.fetch('slot_lengths')
      assert_equal save.fetch('session_id'), restore.fetch('session_id')
      assert_equal save.fetch('session_id'), rows[1].dig('cache', 'file_restore', 'session_id')
      refute_equal save['instance_id'], restore['instance_id']
    ensure
      engine&.close
    end
  end

  def test_rendered_roles_and_image_timing
    trace = AdaptiveRequestStats::Trace.new('id')
    text = "<|start|>user<|message|>\xffSECRET<|start|>tool\xfe<|start|>assistant".b
    prepared = Struct.new(:text, :ids, :images, :prompt_tokens).new(text, [8, 9, -222, -223, 8, 9], {1=>1}, 6)
    request = Struct.new(:chat, :data, :reuse).new(true, {}, true)
    trace.begin_request(prepared, request, 1, 128, 8)
    encoder = Class.new do
      def encode(*) = 1
    end.new
    encoder.extend(AdaptiveRequestStats::ImageTiming)
    AdaptiveRequestStats.collect(trace) { assert_equal 1, encoder.encode([], 0) }
    row = trace.finish
    assert_equal [[0, 'user'], [4, 'assistant']], row[:request][:message_starts]
    assert_equal [[2, 4]], row[:request][:image_ranges]
    assert_equal 1, row[:cache][:images_encoded]
    assert_operator row[:phases][:image_encode_ms], :>=, 0
    refute_match(/SECRET|tool"|222|223/, row[:request].to_json)
  end

  def test_budget_drop
    cache = Cache.new(512, ram_mib: 1)
    cache.instance_variable_set(:@budget, 1)
    with_log(cache: cache) do |client, log|
      client.post('/v1/chat/completions', chat('abcSECRET'))
      c = JSON.parse(File.read(log))['cache']
      assert_equal [3], c.fetch('dropped_positions')
      assert_equal 1, c['budget_drops']
    end
  end

  def test_prefixes_and_privacy
    with_log do |client, path|
      a = 'abcSECRET_INPUT'
      ids = [a, a+'123', 'abcSECRET_OTHER', 'xyzSECRET_NEW', a+'1234'].map do |text|
        response = client.post('/v1/chat/completions', chat(text))
        refute_match(/previous_id|instance_id|best_common_n|speculative/, response.to_json)
        response['id']
      end
      refute_match(/SECRET|messages":\[|tokens":\[/, File.read(path))
      assert_equal 0, File.stat(path).mode & 0077
      rows = File.readlines(path).map { |s| JSON.parse(s) }
      assert_equal ids, rows.map { |r| r['id'] }
      assert_equal 1, rows.map { |r| r['instance_id'] }.uniq.size
      first, second, edit, changed, resumed = rows.map { |r| r['cache'] }
      assert_equal 'empty', first['decision']
      assert_equal ids.first, second['previous_id']
      assert_equal a.size, second['previous_prompt_common_n']
      assert_equal 'live', second['source']
      assert_equal false, edit['system_changed']
      assert_equal 3, edit['restore_n']
      assert_equal 'partial', edit['decision']
      assert_equal 'abcSECRET_'.size - 3, edit['recomputed_n']
      assert_equal true, changed['system_changed']
      assert_equal 'no_common_prefix', changed['decision']
      assert_equal 'session', resumed['source']
      assert_equal a.size + 3, resumed['best_common_n']
      assert_equal a.size + 3, resumed['selected_n']
      assert_equal 1, rows.first.dig('request','tool_results')
      assert_equal 1, rows.first.dig('request','tools')
      assert rows.all? { |r| r['phases'].values.all? { |v| v >= 0 } }
    end
  end

  def test_cache_disabled_no_checkpoint_and_sse
    with_log(budget: 0) do |client, path|
      %w[abcSECRET_1 abcSECRET_2].each { |text| client.post('/v1/completions', prompt: text) }
      client.post('/v1/completions', prompt: 'abcSECRET_2', stream: true, cache_prompt: false,
                  timings_per_token: true, stream_options: {include_usage: true}) do |event|
        refute_match(/best_common_n|previous_id|instance_id/, event.to_json)
      end
      _, miss, disabled = File.readlines(path).map { |s| JSON.parse(s) }
      assert_equal 'no_reusable_position', miss.dig('cache','decision')
      assert_equal 10, miss.dig('cache','best_common_n')
      assert_equal 'disabled', disabled.dig('cache','decision')
      assert_nil disabled.dig('cache','best_common_n')
      assert disabled.dig('request','stream')
    end
  end

  # Advance the scheduler clock only after the second request has queued.
  # The real Citri lock and cache must park the first request and restore it.
  class TurnCache < Cache
    attr_reader :started, :events

    def initialize
      super(512, ram_mib: 1)
      @started, @events = Queue.new, []
      @gpu.define_singleton_method(:clock) { @test_clock || 0.0 }
      @gpu.define_singleton_method(:advance) { @test_clock = 2.0 }
    end

    def decode(ids, boundary, limit, sampling, seed, timings)
      if ids.size == 100
        @events << :started
        @started << true
        Thread.pass until @gpu.wanted?
        @gpu.advance
        yield_generation
        raise 'lost prompt state' unless @target.tokens == ids[0...-1]
        @events << :resumed
      else
        @events << :short
      end
      super
    end
  end

  def test_parallel_handoff
    cache = TurnCache.new
    with_log(parallel: 2, cache: cache, response_info: 'full') do |client, path|
      Timeout.timeout(5) do
        long = Thread.new { client.post('/v1/completions', prompt: 'x'*100, seed: 101) }
        cache.started.pop
        short = client.post('/v1/completions', prompt: 'y'*10, seed: 202)
        assert_equal 202, short.dig('generation_settings', 'seed')
        assert_equal 101, long.value.dig('generation_settings', 'seed')
        assert_equal 2, short.dig('engine_options', 'parallel')
        assert_equal 100, long.value.dig('usage', 'prompt_tokens')
        assert_equal [:started, :short, :resumed], cache.events
        rows = File.readlines(path).map { |line| JSON.parse(line) }
        assert_equal [0, 1], rows.map { |r| r.dig('cache', 'gpu_handoffs') }.sort
        assert_operator rows.sum { |r| r.dig('phases', 'gpu_resume_wait_ms') }, :>, 0
        assert_equal [10, 100], rows.map { |r| r.dig('request', 'input_n') }.sort
        assert rows.all? { |r| r.dig('engine_options', 'parallel') == 2 }
      ensure
        long&.kill&.join
      end
    end
  end

  def test_parallel_requests_and_disconnect
    with_log do |client, path|
      assert_raises(Citri::LocalClient::Error) { client.post('/v1/completions', prompt: 'SECRET', cancel: true) }
      assert_nil AdaptiveRequestStats.current
      responses = [100, 300].map do |n|
        Thread.new { client.post('/v1/completions', prompt: 'x'*n) }
      end.map(&:value)
      cancelled, *rows = File.readlines(path).map { |s| JSON.parse(s) }
      assert_equal 'disconnect', cancelled['finish_reason']
      assert_nil cancelled['timings']
      assert_equal [100, 300], responses.map { |res| rows.find { |r| r['id']==res['id'] }.dig('request','input_n') }
    end
  end
end
