require_relative 'greedy'

class Citri::Engine::MuseGlimmer15::RX7900XTX
  reference = DFlash2.method(:propose)
  DFlash2.singleton_class.prepend(GreedyProposals)
  fast = DFlash2.method(:propose)
  handle = Struct.new(:raw) { def lattice(*) = raw.byteslice(0, 7*1088); def rest_lattice = raw.byteslice(7*1088..) }
  sample = Sampling.new(temperature: 0)
  random = Random.new(42)
  cases = 0
  # Exercise every predecessor column, non-leading maxima, ties, and both
  # confidence thresholds. Reuse a full-confidence lattice for timing.
  64.times do |n|
    raw = (0...15).map do |i|
      ids = (1..16).map { |j| 16*i + j }
      scores = (0...16).flat_map do |j|
        row = Array.new(16) { -random.rand * 2 }
        row[(i+j+n)%16] = i < n%16 ? 12.0 : random.rand * 4
        row.fill(0.0) if n == 0
        row
      end
      (ids + scores).pack('e*')
    end.join
    fake = handle.new(raw)
    [2, 8, 9, 10, 11, 16].product([0.0, 0.35, 0.65]).each do |width, threshold|
      results = [reference, fast].map do |fn|
        rng = Random.new(9)
        [fn.call(fake, 0, 0, width, sample, rng, threshold), rng.rand]
      end
      raise "proposal mismatch #{n}, #{width}, #{threshold}" unless results.first == results.last
      cases += 1
    end
    next unless n == 63 && ENV['BENCH_GREEDY']
    [reference, fast].each do |fn|
      rng = Random.new(9)
      run = -> { fn.call(fake, 0, 0, 16, sample, rng, 0.35) }
      100.times { run.call }
      GC.start
      alloc = GC.stat(:total_allocated_objects)
      start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      5000.times { run.call }
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
      puts format('%s %.2f us/round, %.1f objects/round', fn.owner, elapsed*200,
                  (GC.stat(:total_allocated_objects)-alloc)/5000.0)
    end
  end
  puts "#{cases} greedy proposal and RNG comparisons passed"
end
