# API only: use Citri's own cache, template, tool parser and SSE implementation.
require_relative 'vision'
require 'rack'
require 'rackup'
require 'citri/engine/museglimmer15/rx7900xtx'
require_relative 'engine_identity'
require_relative 'dflash_stats'
require_relative 'slot_save'


class LocalGlimmer < Citri::Engine::MuseGlimmer15::RX7900XTX
  include AdaptiveEngineIdentity

  def initialize(...)
    started = AdaptiveRequestStats.now
    super
    finished = AdaptiveRequestStats.now
    @startup_ms = {engine: (finished - started).round(3), plan: @plan_ms,
                   after_plan: (finished - @planned_at).round(3)} if @planned_at
  end

  def plan_memory(...)
    started = AdaptiveRequestStats.now
    super
  ensure
    @planned_at = AdaptiveRequestStats.now
    @plan_ms = (@planned_at - started).round(3)
  end
  private :plan_memory

  def properties
    super.merge(draft: File.basename(@draft), prefill_batch: MuseGlimmer::RING_SLACK,
                kv: {sliding: 'bf16-as-f16', full: 'asymmetric-q4'})
  end

  def engine_settings
    vision = @images ? (ENV['CITRI_VISION_GPU'] == '1' ? 'gpu' : 'cpu') : 'off'
    super.merge(@cache.adaptive_settings, slot_save_mode: ENV.fetch('CITRI_SLOT_SAVE_MODE', 'full'),
                quant: ENV.fetch('TARGET_QUANT', 'Q4_K_XL'),
                dflash2: !!@draft, prefill_batch: MuseGlimmer::RING_SLACK,
                kv: {sliding: 'bf16-as-f16', full: 'asymmetric-q4'}, vision: vision,
                time_slice_ms: (Citri::GPULock::SLICE * 1000).round)
  end
  private :engine_settings

  def call(env)
    path = env['PATH_INFO']
    return super unless %w[/tokenize /apply-template].include?(path)
    return openai_error(env, 405, 'Use POST') unless env['REQUEST_METHOD'] == 'POST'
    data = JSON.parse(env.fetch('rack.input').read)
    raise ArgumentError, 'expected a JSON object' unless data.is_a?(Hash)
    if path == '/tokenize'
      text = data['content']
      raise ArgumentError, 'expected text content' unless text.is_a?(String)
      result = {tokens: Vocab.tokens(@vocab, text, data.fetch('parse_special',true), data.fetch('add_special',false))}
    else
      req = Citri::OpenAI::Request.new(chat: true, data: data, sampling: {})
      prompt = prepare(req).conversation.prompt.b.delete(Chat::OPEN).delete(Chat::CLOSE)
      result = {prompt: prompt.force_encoding('UTF-8')}
    end
    [200, {'content-type'=>'application/json'}, [JSON.generate(result)]]
  rescue ArgumentError, JSON::ParserError => e
    openai_error(env, 400, e.message)
  end

  # Citri upstream accepts only auto/none. Restrict its tool list for a
  # forced choice and require a parsed call rather than returning bare text.
  def prepare(request)
    data = request.data
    choice = data['tool_choice']
    return super unless request.chat && (choice == 'required' || choice.is_a?(Hash))
    tools = data['tools']
    raise ArgumentError, 'tool_choice requires tools' unless tools.is_a?(Array) && !tools.empty?
    if choice.is_a?(Hash)
      name = choice.dig('function','name')
      raise ArgumentError, 'expected a named function' unless choice['type']=='function' && name.is_a?(String)
      tools = tools.select { |t| t.dig('function','name') == name }
      raise ArgumentError, 'unknown tool name' if tools.empty?
    end
    messages = data['messages']
    raise ArgumentError, 'missing messages' unless messages.is_a?(Array) && !messages.empty?
    required = {'role'=>'developer', 'content'=>'You must invoke one of the supplied tools in this turn. Do not answer in prose.'}
    super(request.dup.tap { |r| r.data = data.merge('tools'=>tools, 'tool_choice'=>'auto', 'messages'=>[required,*messages]) })
  end

  def complete(prepared, request, limit, timings, &emit)
    choice = request.data['tool_choice']
    return super unless request.chat && (choice == 'required' || choice.is_a?(Hash))
    result = super(prepared, request, limit, timings) { |field,value| emit.call(field,value) if field == :tool_calls }
    raise ArgumentError, 'model did not complete the required tool call' unless result.first == 'tool_calls'
    result
  end
end

managed = ENV['CITRI_MANAGED'] == '1'
port = managed ? 0 : Integer(ENV.fetch('PORT'))
abort 'expected an unprivileged port' unless managed || (1024..65535).cover?(port)
require_relative "cvec"
cvec_settings = LocalGlimmer::ControlVector.install(ARGV.drop(2), File.dirname(ARGV.first))
vision = VisionConfig.configure(ARGV.fetch(0))
require_relative 'xtx'
backend = ENV.key?('CITRI_VISION_GPU') ? 'gpu (on demand)' : 'cpu'
warn vision[:vision] ? "vision: #{backend}, #{File.basename(vision[:mmproj])}" : 'vision: off'
engine = LocalGlimmer.new(recode: ENV.fetch('TARGET_QUANT', 'Q4_K_XL') == 'Q4_K_XL', model: ARGV.fetch(0), draft: ARGV.fetch(1), **vision,
                          model_id: 'muse-glimmer-1.5-30b', context_size: Integer(ENV.fetch('CONTEXT_SIZE', '131072')),
                          response_info: ENV.fetch('CITRI_RESPONSE_INFO', 'standard'),
                          cache_size: Integer(ENV.fetch('CITRI_CACHE_SIZE', '4096'), 10),
                          parallel: Integer(ENV.fetch('CITRI_PARALLEL', '1'), 10), cvec_settings: cvec_settings)
begin
  unless ENV['CITRI_SLOT_SAVE_PATH'].to_s.empty?
    engine.slot_save_path = ENV['CITRI_SLOT_SAVE_PATH']
    AdaptiveSlotSave.install(engine.prompt_cache, ENV.fetch('CITRI_SLOT_SAVE_MODE', 'full'))
  end
  AdaptiveDFlashStats.install(engine)
  Rackup::Handler::WEBrick.run(engine, Host: '127.0.0.1', Port: port, AccessLog: [], MaxClients: [8, engine.parallel].max) do |server|
    %w[TERM INT].each { |sig| trap(sig) { server.shutdown } }
    if managed
      IO.open(3, 'w') { |io| io.puts(server.config[:Port]) }
    end
  end
ensure
  engine.close
end
