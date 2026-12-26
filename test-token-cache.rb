require_relative 'token-cache'

class Citri::Engine::MuseGlimmer15::RX7900XTX
  path = File.join(ENV.fetch('WEIGHTS_DIR', '/usr/local/share/llm-model/muse-glimmer-1.5'),
                   "Muse-Glimmer-1.5-30B-UD-#{ENV.fetch('TARGET_QUANT', 'Q4_K_XL')}.gguf")
  Vocab.singleton_class.prepend(CachedTokens)
  vocab = Vocab.open(path)
  cache = vocab.instance_variable_get(:@citri_pieces) or raise 'missing vocabulary cache'
  vocab.instance_variable_set(:@citri_pieces, nil)
  begin
    specials = Vocab.specials(vocab).sort_by { |_, text, _| -text.bytesize }
    messages = [{'role'=>'user', 'content'=>'ログを確認してください。'}]
    prompts = 8.times.map do |i|
      messages << {'role'=>'assistant', 'content'=>"Inspection #{i}"}
      messages << {'role'=>'user', 'content'=>("履歴 #{i} <|eot|>\n" + ("def check_#{i}(input): return input.strip()\n" * 120))}
      MuseChat.new(messages, [], 'auto', reasoning: 'low').prompt
    end
    open_mark, close_mark = Chat::OPEN, Chat::CLOSE
    tool_messages = [
      {'role'=>'user', 'content'=>'ログを確認してください。'},
      {'role'=>'assistant', 'tool_calls'=>[
        {'id'=>'call_1', 'type'=>'function',
         'function'=>{'name'=>'inspect_log', 'arguments'=>'{"query":"<|eot|>"}'}}
      ]},
      {'role'=>'tool', 'tool_call_id'=>'call_1', 'content'=>'結果 <|start|> <|eot|>'}
    ]
    tools = [{'type'=>'function', 'function'=>{'name'=>'inspect_log'}}]
    overlapping_specials = [[-1, 'abc', false], [-2, 'ab', true], [-3, 'abc', true], [-4, '', true]]
    cases = {
      'adjacent special tokens' => [specials, '<|start|><|message|><|eot|>'.b],
      'special across opening mark' => [specials, "<|eo#{open_mark}t|>#{close_mark}<|eot|>".b],
      'special across closing mark' => [specials, "#{open_mark}<|eo#{close_mark}t|><|eot|>".b],
      'fake specials in user text' => [specials, '<|eot|>'.b + open_mark + '日本語 <|start|><|eot|>'.b + close_mark + '<|eot|>'.b],
      'overlapping specials in caller order' => [overlapping_specials, "abc#{open_mark}abc#{close_mark}abc".b],
      'tool call history' => [specials, MuseChat.new(tool_messages, tools, 'auto', reasoning: 'low').prompt]
    }
    tokenize_cases = -> { cases.transform_values { |entries, text| Chat.tokens(vocab, Chat.index_specials(entries), text) } }
    expected_cases = tokenize_cases.call
    run = -> { prompts.map { |text| Chat.tokens(vocab, Chat.index_specials(specials), text) } }
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    expected = run.call
    mid = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    vocab.instance_variable_set(:@citri_pieces, cache)
    actual = run.call
    finish = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    raise 'history token mismatch' unless expected == actual
    tokenize_cases.call.each do |name, ids|
      raise "token mismatch for #{name}" unless ids == expected_cases.fetch(name)
    end
    puts format('8 growing histories, %d final tokens, uncached %.2f ms, cached %.2f ms',
                actual.last.size, (mid-start)*1000, (finish-mid)*1000)
    text = 'hello' * 100
    ids = Vocab.tokens(vocab, text, false, false)
    ids.clear
    raise 'mutable cache value' if Vocab.tokens(vocab, text, false, false).empty?
    10.times { |i| cache.fetch(i.to_s * 524288) { [i] } }
    raise 'failed eviction' unless cache.fetch('0' * 524288) { [:new] } == [:new]
  ensure
    Vocab.close(vocab)
  end
end
