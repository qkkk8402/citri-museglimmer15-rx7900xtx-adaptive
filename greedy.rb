class Citri::Engine::MuseGlimmer15::RX7900XTX
  module GreedyProposals
    # Each lattice row contains 16 distinct top token IDs and 16 conditional
    # logit vectors, all fp32. Only the winning ID and its probability matter
    # for greedy verification. Keep the standard proposal ABI and RNG sequence.
    def propose(handle, pos, anchor, width, sampling, rng, min_confidence, adaptive = nil)
      return super if adaptive || !sampling.greedy_throughout?
      survival = 1.0
      scored = 0
      raw = handle.lattice(pos, anchor)
      predecessor = 0
      proposals = []
      (width - 1).times do |i|
        if (i - scored) * 1088 == raw.bytesize
          break if survival < DFlash2::LONG_SURVIVAL
          raw, scored = handle.rest_lattice, i
        end
        base = (i - scored) * 1088
        logits = raw.unpack('e16', offset: base + 64 * (1 + predecessor))
        peak = logits.max
        predecessor = logits.index(peak)
        if min_confidence.positive?
          # Preserve Sampling.distribution's compensated limit and sequential
          # accumulation, including ties and probabilities near the threshold.
          weights = logits.map! { |v| Math.exp(v - peak) }
          limit = weights.sum
          total = 0.0
          weights.each do |w|
            total += w
            break if total >= limit
          end
          survival *= 1.0 / total
          break if scored.zero? && survival < min_confidence
        end
        id = raw.unpack1('e', offset: base + 4 * predecessor).to_i
        rng.rand
        proposals << [id, {id => 1.0}]
        sampling = sampling.after_token(id)
      end
      proposals
    end
  end
end
