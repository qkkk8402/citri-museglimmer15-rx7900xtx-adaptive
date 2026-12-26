# frozen_string_literal: true

# Adapted from Citri Muse Glimmer 1.5 RX7900XTX DFlash2, release 0.3.7:
# https://github.com/kazuho/citri-museglimmer15-rx7900xtx/tree/0b049983cc78dcbacd09693858dab79ac3ea63a0
# MIT License
#
# Copyright (c) 2026 Kazuho Oku
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.

class Citri::Engine::MuseGlimmer15::RX7900XTX
  # Only the experiment's fixed-width candidate policy differs from upstream.
  # Use the engine's own sampling, branch verification, and cache management.
  module ExperimentTree
    def tree(handle, position, anchor, width, sampling, pace)
      return super unless sampling.greedy_throughout? && !sampling.penalties?
      raw = handle.lattice(position, anchor)
      raw += handle.rest_lattice if width > 8
      ids, parents = best_first(raw, width)
      ms = DFlash2::DRAFT_MS + DFlash2.verify_ms(position, width > 8)
      ms += DFlash2::REST_MS if width > 8
      [ids, parents, ms]
    end

    # citri-experiment's "BFS": best-first by cumulative probability.
    # Keep the most likely chain contiguous so commits can skip cache moves.
    def best_first(raw, width)
      frontier = []
      ids, parents, depths, first = [nil], [nil], [0], {}
      expand = lambda do |row, predecessor, reach|
        depth = depths[row]
        return if depth >= raw.bytesize / 1088
        scores = raw.byteslice(depth * 1088 + 64 * (1 + predecessor), 64).unpack('e16')
        peak = scores.max
        weights = scores.map { |v| Math.exp((v - peak) / 1.5) }
        total = weights.sum
        choices = weights.each_with_index.map { |w, k| [w / total, k] }.sort_by { |prob, _| -prob }
        frontier << [reach * choices.first.first, row, choices, 0, reach]
      end
      expand.call(0, 0, 1.0)
      while ids.size < width && (best = frontier.max_by(&:first))
        chance, parent, choices, rank, reach = best
        frontier.delete(best)
        column = choices[rank].last
        row = ids.size
        ids << raw.unpack1('e', offset: depths[parent] * 1088 + column * 4).to_i
        parents << parent
        depths << depths[parent] + 1
        first[parent] ||= row
        if rank + 1 < choices.size
          frontier << [reach * choices[rank + 1].first, parent, choices, rank + 1, reach]
        end
        expand.call(row, column, chance)
      end
      order = [0]
      order << first[order.last] while first[order.last]
      order.concat((0...ids.size).to_a - order)
      place = order.each_with_index.to_h
      [ids.values_at(*order.drop(1)), parents.values_at(*order).map { |r| r && place.fetch(r) }]
    end

  end
  DFlash2.singleton_class.prepend(ExperimentTree)
end
