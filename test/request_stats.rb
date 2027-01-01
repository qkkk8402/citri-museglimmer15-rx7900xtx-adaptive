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
