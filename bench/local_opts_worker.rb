#!/usr/bin/env ruby
# Worker process for bench/local_opts.sh:
# Evaluates opt-in local patches (CITRI_FULL64, CITRI_PENALTY_TREE) in clean separate processes.
require 'json'
require 'citri/engine/museglimmer15/rx7900xtx'
require 'citri/local_client'
require_relative '../server/xtx'

M = Citri::Engine::MuseGlimmer15::RX7900XTX
mode     = ARGV.fetch(0) # 'vram', 'prefill', 'penalty', 'combined'
tag      = ARGV.fetch(1)
out_json = ARGV.fetch(2)
profile  = ARGV[3] || 'quick'

MODEL_PATH = ENV['CITRI_MODEL'] || '/usr/local/share/llm-model/muse-glimmer-1.5/Muse-Glimmer-1.5-30B-UD-Q4_K_XL.gguf'
DRAFT_PATH = ENV['CITRI_DRAFT'] || '/usr/local/share/llm-model/muse-glimmer-1.5/dflash-Muse-Glimmer-1.5-30B-Q4_K_M.gguf'

def ngram_rep_rate(items, n = 4)
  return 0.0 if items.size < n
  grams = items.each_cons(n).to_a
  1.0 - grams.uniq.size.fdiv(grams.size)
end

def text_rep_rate(text, vocab = nil, n = 4)
  if vocab
    toks = M::Vocab.tokens(vocab, text)
    return ngram_rep_rate(toks, n)
  end
  ngram_rep_rate(text.scan(/\S+/), n)
end

res = {
  'mode' => mode, 'tag' => tag, 'profile' => profile,
  'env' => {
    'CITRI_FULL64' => ENV['CITRI_FULL64'] || '0',
    'CITRI_PENALTY_TREE' => ENV['CITRI_PENALTY_TREE'] || '0',
    'CITRI_GATE_BESIDE' => ENV['CITRI_GATE_BESIDE'] || '1'
  }
}

case mode
when 'vram'
  M::Graph.check_temporaries = true
  t_gguf = M::GGUF.new(MODEL_PATH, recode: true)
  d_gguf = M::GGUF.new(DRAFT_PATH)
  taps   = d_gguf.metadata.fetch('dflash.target_layers')
  rows = {}
  [4096, 32767, 32768, 70000, 131072].each do |cap|
    gs = M::MuseVerifierGraph.body(t_gguf, cap, taps: taps, batch: 512, split_temporaries: false)
    mib = 0.0
    gs.each_with_index do |g, idx|
      c = g.instance_variable_get(:@temporary_conflicts)
      raise "cap=#{cap} group=#{idx} temporary_conflicts=#{c.inspect}" unless c.empty?
      g.check_prefill_ranges
      mib += g.instance_variable_get(:@words) * 4.0 / (1024.0 * 1024.0)
    end
    # Also check split_temporaries: true at 70K
    if cap == 70000
      M::MuseVerifierGraph.body(t_gguf, cap, taps: taps, batch: 512, split_temporaries: true).each do |g|
        raise "split_temp conflicts" unless g.instance_variable_get(:@temporary_conflicts).empty?
        g.check_prefill_ranges
      end
    end
    rows[cap.to_s] = mib.round(2)
  end
  res['vram_mib'] = rows
  puts format("[%s] VRAM body(7 groups) MiB: %s | temporaries & prefill_ranges OK",
              tag, rows.map { |k, v| "#{k}=#{v}" }.join(' '))

when 'prefill'
  # Build realistic code+doc text from built engine sources (self-contained inside repo)
  src_files = Dir.glob(File.expand_path('../build/engine/{lib,shaders}/**/*', __dir__))
                 .select { |f| File.file?(f) && !f.end_with?('.spv', '.bin') }
                 .sort
  corpus = src_files.map { |f| File.read(f, encoding: 'UTF-8', invalid: :replace, undef: :replace) }.join("\n\n")
  # Repeat corpus enough to exceed 50K tokens (~200KB)
  corpus = (corpus * ((220_000 / corpus.bytesize) + 2))

  lengths = profile == 'full' ? [['2k', 8_000], ['16k', 60_000], ['48k', 178_000]] : [['2k', 8_000], ['16k', 60_000]]

  engine = M.new(model: MODEL_PATH, draft: DRAFT_PATH, vision: false, context_size: 70000, gpu_sessions: 1)
  begin
    client = Citri::LocalClient.new(engine)
    # Warmup
    client.post('/v1/completions', { prompt: 'Warmup.', max_tokens: 8, temperature: 0.0, seed: 1, cache_prompt: false })
    cases = []
    lengths.each do |lbl, chars|
      ptext = corpus.byteslice(0, chars)
      r = client.post('/v1/completions', {
        prompt: ptext, max_tokens: 16, temperature: 0.0,
        min_p: 0, presence_penalty: 0, repetition_penalty: 1,
        seed: 1, cache_prompt: false
      })
      t = r.fetch('timings')
      ptps = t['prompt_n'] * 1000.0 / t['prompt_ms']
      cases << { 'label' => lbl, 'prompt_n' => t['prompt_n'], 'prompt_ms' => t['prompt_ms'], 'prompt_tps' => ptps }
      puts format("[%s] prefill %-3s (n=%5d): %8.1f ms (%6.1f tok/s)", tag, lbl, t['prompt_n'], t['prompt_ms'], ptps)
    end
    res['cases'] = cases
  ensure
    engine.close
  end

when 'penalty'
  # Unseen prompts (distinct from earlier eval-s tasks!) using real MuseChat + MuseSampling
  prompts = [
    ['algo_py', 'Write a concise Python 3 class `IntervalMap` supporting `set(start, end, val)` and `query(point)` on half-open integer intervals, plus a brief usage example.'],
    ['sys_doc', 'Explain how Linux epoll edge-triggered mode differs from level-triggered mode, including common pitfalls like EAGAIN draining and starvation.'],
  ]
  if profile == 'full'
    prompts << ['rb_edit', "Add thread-safe memoization with a `Mutex` and a `clear_cache!` method to this Ruby class and explain the trade-offs:\n```ruby\nclass Fib\n  def compute(n)\n    return n if n < 2\n    compute(n - 1) + compute(n - 2)\n  end\nend\n```"]
    prompts << ['inst_fmt', 'List exactly 5 bullet points comparing Vulkan wave32 and wave64 execution on RDNA3 GPUs. Each bullet must start with a bold heading and stay under 25 words.']
  end

  regimes = [
    ['pres1.5_T0.7', 0.7, 1.5, 1.0],
    ['rep1.1_T0.7',  0.7, 0.0, 1.1],
  ]
  seeds = profile == 'full' ? [801, 802, 803] : [801, 802]
  max_tok = profile == 'full' ? 384 : 256

  engine = M.new(model: MODEL_PATH, draft: DRAFT_PATH, vision: false, context_size: 32768, gpu_sessions: 1)
  begin
    client = Citri::LocalClient.new(engine)
    client.post('/v1/chat/completions', {
      messages: [{ role: 'user', content: 'Reply OK.' }],
      max_tokens: 8, temperature: 0.0, seed: 1,
      chat_template_kwargs: { reasoning_effort: 'low' }, cache_prompt: false
    })
    runs = []
    regimes.each do |rlabel, temp, pres, rep|
      prompts.each do |pname, ptext|
        seeds.each do |seed|
          t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          r = client.post('/v1/chat/completions', {
            messages: [{ role: 'user', content: ptext }],
            max_tokens: max_tok, temperature: temp, top_p: 0.95, top_k: 64,
            min_p: 0, presence_penalty: pres, repetition_penalty: rep,
            seed: seed, chat_template_kwargs: { reasoning_effort: 'low' }, cache_prompt: false
          })
          wall_ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0
          choice = r.fetch('choices').first
          text = choice.fetch('message')['content'] || ''
          t = r.fetch('timings')
          tps = t['predicted_n'] * 1000.0 / t['predicted_ms']
          rep4 = text_rep_rate(text, nil, 4)
          eog = choice['finish_reason'] == 'stop'
          runs << {
            'regime' => rlabel, 'prompt' => pname, 'seed' => seed,
            'predicted_n' => t['predicted_n'], 'predicted_ms' => t['predicted_ms'],
            'wall_ms' => wall_ms, 'decode_tps' => tps,
            'rep4_pct' => (rep4 * 100.0).round(2), 'eog' => eog
          }
          puts format("[%s] %-12s %-8s s=%d: %3d tok %6.1f ms (%6.1f tok/s) | rep4=%4.1f%% eog=%s",
                      tag, rlabel, pname, seed, t['predicted_n'], t['predicted_ms'], tps, rep4 * 100.0, eog)
        end
      end
    end
    res['runs'] = runs
  ensure
    engine.close
  end

when 'combined'
  # Fixed-history 2-turn cache reuse + 16K prefill + penalized decode with BOTH patches active.
  # Turn 2 uses a FIXED assistant message so cache_n and new prompt_n are identical across OFF/ON!
  engine = M.new(model: MODEL_PATH, draft: DRAFT_PATH, vision: false, context_size: 70000, gpu_sessions: 1)
  vocab = M::Vocab.open(MODEL_PATH)
  begin
    client = Citri::LocalClient.new(engine)
    client.post('/v1/chat/completions', {
      messages: [{ role: 'user', content: 'Say OK.' }],
      max_tokens: 8, temperature: 0.0, seed: 1,
      chat_template_kwargs: { reasoning_effort: 'low' }, cache_prompt: false
    })
    src_files = Dir.glob(File.expand_path('../build/engine/{lib,shaders}/**/*', __dir__))
                   .select { |f| File.file?(f) && !f.end_with?('.spv', '.bin') }
                   .sort
    doc = src_files.map { |f| File.read(f, encoding: 'UTF-8', invalid: :replace, undef: :replace) }.join("\n\n").byteslice(0, 56_000)
    fixed_asst = "Key invariants verified: finite non-negative temperature, top_k in 1..64, top_p in (0, 1], min_p in [0, 1], and finite penalties."
    turn1_msgs = [{ role: 'user', content: "Review this codebase excerpt and summarize its key scheduling invariants in 4 concise bullets:\n\n#{doc}" }]
    r1 = client.post('/v1/chat/completions', {
      messages: turn1_msgs, max_tokens: 256, temperature: 0.7, top_p: 0.95, top_k: 64,
      presence_penalty: 0.5, repetition_penalty: 1.05, seed: 901,
      chat_template_kwargs: { reasoning_effort: 'low' }, cache_prompt: true
    })
    c1 = r1.fetch('choices').first
    t1 = r1.fetch('timings')
    # Turn 2 appends a FIXED assistant turn + identical user followup -> exact same cache_n & prompt_n!
    turn2_msgs = turn1_msgs + [
      { role: 'assistant', content: fixed_asst },
      { role: 'user', content: 'Now list 3 concrete edge cases callers should test, in 3 short bullets.' }
    ]
    r2 = client.post('/v1/chat/completions', {
      messages: turn2_msgs, max_tokens: 256, temperature: 0.7, top_p: 0.95, top_k: 64,
      presence_penalty: 0.5, repetition_penalty: 1.05, seed: 902,
      chat_template_kwargs: { reasoning_effort: 'low' }, cache_prompt: true
    })
    c2 = r2.fetch('choices').first
    t2 = r2.fetch('timings')
    turns = [[1, c1, t1], [2, c2, t2]].map do |tn, c, t|
      txt = c.fetch('message')['content'] || ''
      {
        'turn' => tn, 'prompt_n' => t['prompt_n'], 'cache_n' => t['cache_n'] || 0,
        'prompt_ms' => t['prompt_ms'], 'predicted_n' => t['predicted_n'],
        'predicted_ms' => t['predicted_ms'], 'decode_tps' => t['predicted_n'] * 1000.0 / t['predicted_ms'],
        'finish' => c['finish_reason'], 'rep4_tok_pct' => (text_rep_rate(txt, vocab, 4) * 100.0).round(2)
      }
    end
    turns.each do |tr|
      puts format("[%s] turn=%d prompt=%5d (cached=%5d) pf=%7.1f ms | dec=%3d tok (%6.1f tok/s) | tok_rep4=%4.1f%% finish=%s",
                  tag, tr['turn'], tr['prompt_n'], tr['cache_n'], tr['prompt_ms'],
                  tr['predicted_n'], tr['decode_tps'], tr['rep4_tok_pct'], tr['finish'])
    end
    res['turns'] = turns
  ensure
    engine.close
  end

when 'longgen'
  # Long generation (1,536 max_tokens) to test natural EOG completion, token-ID 4-gram repetition, and code correctness.
  tasks = [
    ['algo_py', 'Write a clean Python 3 class `IntervalMap` with `set(self, start: int, end: int, val: int)` and `query(self, point: int)` (returns val or None) for half-open integer intervals [start, end), handling overwrites and splitting. Output a single ```python code block with brief docstrings.'],
    ['sys_doc', 'Write a thorough technical guide explaining Linux epoll edge-triggered vs level-triggered mode, covering non-blocking reads, EAGAIN draining, EPOLLONESHOT, and starvation avoidance with concise C pseudocode.'],
    ['inst_5',  'List exactly 5 numbered points comparing Vulkan wave32 and wave64 execution on AMD RDNA3 GPUs. Each point must start with a bold title and be 2-3 sentences long.'],
  ]
  engine = M.new(model: MODEL_PATH, draft: DRAFT_PATH, vision: false, context_size: 32768, gpu_sessions: 1)
  vocab = M::Vocab.open(MODEL_PATH)
  begin
    client = Citri::LocalClient.new(engine)
    client.post('/v1/chat/completions', {
      messages: [{ role: 'user', content: 'Say OK.' }],
      max_tokens: 8, temperature: 0.0, seed: 1,
      chat_template_kwargs: { reasoning_effort: 'low' }, cache_prompt: false
    })
    runs = []
    [['pres0.5_rep1.05', 0.7, 0.5, 1.05, 911],
     ['pres1.5_T0.7',    0.7, 1.5, 1.00, 912]].each do |rlabel, temp, pres, rep, seed|
      tasks.each do |tname, ptext|
        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        r = client.post('/v1/chat/completions', {
          messages: [{ role: 'user', content: ptext }],
          max_tokens: 1536, temperature: temp, top_p: 0.95, top_k: 64,
          min_p: 0, presence_penalty: pres, repetition_penalty: rep,
          seed: seed, chat_template_kwargs: { reasoning_effort: 'low' }, cache_prompt: false
        })
        wall_ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0
        c = r.fetch('choices').first
        txt = c.fetch('message')['content'] || ''
        t = r.fetch('timings')
        tps = t['predicted_n'] * 1000.0 / t['predicted_ms']
        rep4 = text_rep_rate(txt, vocab, 4) * 100.0
        runs << {
          'regime' => rlabel, 'task' => tname, 'seed' => seed,
          'predicted_n' => t['predicted_n'], 'predicted_ms' => t['predicted_ms'], 'wall_ms' => wall_ms,
          'decode_tps' => tps, 'eog' => c['finish_reason'] == 'stop', 'finish' => c['finish_reason'],
          'tok_rep4_pct' => rep4.round(2), 'content' => txt
        }
        puts format("[%s] %-15s %-8s: %4d tok %7.1f ms (%6.1f tok/s) | finish=%-6s tok_rep4=%4.1f%%",
                    tag, rlabel, tname, t['predicted_n'], t['predicted_ms'], tps, c['finish_reason'], rep4)
      end
    end
    res['runs'] = runs
  ensure
    engine.close
  end
else
  raise ArgumentError, "unknown mode: #{mode}"
end

File.write(out_json, JSON.pretty_generate(res))
