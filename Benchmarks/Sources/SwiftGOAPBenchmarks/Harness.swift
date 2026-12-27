import Foundation

// MARK: - What a benchmark is

/// One thing worth timing.
///
/// `run` performs the operation `n` times in a loop of its own and returns a
/// checksum built from every result. Keeping the loop inside the benchmark
/// means nothing is called per iteration but the operation itself, which is
/// what makes operations of a nanosecond or two measurable at all. The
/// checksum does two jobs: the optimiser cannot drop work whose result is
/// summed and handed back, and a run that gives a different sum for the same
/// `n` is not doing the same work each time.
struct Benchmark {
    /// The section the benchmark is reported under.
    let group: String
    /// What is measured, e.g. "chain plan (10 steps)".
    let name: String
    /// The flavour, where the same thing is measured several ways.
    let variant: String?
    /// What one iteration is, for the "per second" column.
    let unit: String
    /// Says what is wrong with the scenario, or `nil` when it does what its
    /// name claims. Run once before any timing: a benchmark of a planner
    /// that quietly finds no plan measures nothing.
    let check: () -> String?
    /// Whether the same `n` always gives the same checksum. False for a
    /// benchmark that carries state from one batch to the next on purpose —
    /// a cache that stays warm, a stream of inputs that never repeats.
    let repeatable: Bool
    /// The fewest iterations a sample may hold. Above 1 for work whose cost
    /// comes in bursts — a cache that evicts every thousandth insertion — so
    /// that every sample holds several bursts and they average out.
    let minimumIterations: Int
    /// How many search nodes one iteration expands, for benchmarks that are
    /// one search or a fixed set of them. With it the report can give the
    /// time per node, which tells a search that got slower at each node from
    /// one that now visits more of them. Asked once, before timing.
    let expansions: (() -> Int)?
    /// What the scenario does, counted — nodes expanded, cache hits,
    /// searches an agent made — for benchmarks where that is worth pinning
    /// down. Unlike a timing, the counts are the same on every machine and
    /// in every build; see Counters.swift. The closure works on a scenario
    /// of its own and leaves alone anything `run` carries from batch to
    /// batch, so counting changes nothing that is timed.
    let counters: (() -> [Count])?
    let run: (Int) -> Int

    var id: String {
        variant.map { "\(group)/\(name)/\($0)" } ?? "\(group)/\(name)"
    }
}

/// The benchmarks, in the order they are reported.
struct Registry {
    private(set) var benchmarks: [Benchmark] = []
    private(set) var descriptions: [String: String] = [:]
    private(set) var groups: [String] = []

    mutating func group(_ name: String, _ description: String) {
        if !groups.contains(name) { groups.append(name) }
        descriptions[name] = description
    }

    mutating func add(
        _ group: String,
        _ name: String,
        variant: String? = nil,
        unit: String = "op",
        repeatable: Bool = true,
        minimumIterations: Int = 1,
        expansions: (() -> Int)? = nil,
        counters: (() -> [Count])? = nil,
        check: @escaping () -> String? = { nil },
        _ run: @escaping (Int) -> Int
    ) {
        if !groups.contains(group) { groups.append(group) }
        let benchmark = Benchmark(
            group: group, name: name, variant: variant, unit: unit,
            check: check, repeatable: repeatable, minimumIterations: minimumIterations,
            expansions: expansions, counters: counters, run: run
        )
        precondition(
            !benchmarks.contains { $0.id == benchmark.id },
            "two benchmarks are called \(benchmark.id)"
        )
        benchmarks.append(benchmark)
    }
}

// MARK: - Keeping the optimiser honest

/// Takes a value and does nothing with it, in a way the optimiser cannot see
/// through: the function is neither inlined nor optimised, so the caller has
/// to produce the value.
@inline(never) @_optimize(none)
func blackHole<T>(_ value: T) {}

// MARK: - Measuring

struct Options {
    var filters: [String] = []
    /// Samples kept per benchmark, taken in `rounds` passes over the suite.
    var samples = 30
    /// Passes over the whole suite. See `measure(_:options:progress:)`.
    var rounds = 5
    /// Take every round in this process instead of a fresh one each: for a
    /// profiler or a debugger, which follow one process.
    var oneProcess = false
    /// How long one sample runs, in milliseconds.
    var sampleMilliseconds = 10.0
    var jsonPath: String?
    var comparePath: String?
    /// Results saved earlier, to report or compare instead of measuring.
    var resultsPath: String?
    /// A name for the run, saved with it: "before", "cross-module".
    var label: String?
    /// A change below this many percent is not reported as one.
    var thresholdPercent = 5.0
    var failOnRegression = false
    /// Check every scenario and run it once, without timing.
    var smoke = false
    var list = false
    var allowDebug = false
    /// Print the counts of what the scenarios do.
    var printCounters = false
    /// Write those counts to this file.
    var writeCountersPath: String?
    /// Compare them with this file, and fail if any differs.
    var checkCountersPath: String?

    var wantsCounters: Bool { printCounters || writeCountersPath != nil || checkCountersPath != nil }
}

/// The timings of one benchmark: nanoseconds per iteration, one value per
/// sample.
struct Measurement: Codable {
    let id: String
    let group: String
    let name: String
    let variant: String?
    let unit: String
    /// Iterations in each sample.
    let iterations: Int
    /// Nanoseconds per iteration, in the order the samples were taken.
    let samples: [Double]
    /// Whether every sample returned the same checksum.
    let deterministic: Bool
    /// Search nodes expanded per iteration, where the benchmark says.
    var expansions: Int?

    private var sorted: [Double] { samples.sorted() }

    private func quantile(_ q: Double) -> Double {
        let values = sorted
        guard values.count > 1 else { return values.first ?? .nan }
        let position = q * Double(values.count - 1)
        let lower = Int(position.rounded(.down))
        let upper = Swift.min(lower + 1, values.count - 1)
        let weight = position - Double(lower)
        return values[lower] * (1 - weight) + values[upper] * weight
    }

    /// The typical time. The median, not the mean: a sample that an
    /// interrupt or another process landed on is slow by any amount, and one
    /// such sample should not move the result.
    var median: Double { quantile(0.5) }
    /// The fastest sample: the nearest any of them came to the time the
    /// work takes when nothing else gets in the way.
    var minimum: Double { sorted.first ?? .nan }
    /// Where the fast end of the samples lies: a tenth of them are faster.
    /// Steadier than `minimum`, which is one sample.
    var fastEnd: Double { quantile(0.1) }
    var lowerQuartile: Double { quantile(0.25) }
    var upperQuartile: Double { quantile(0.75) }
    /// How far the middle half of the samples reaches either side of the
    /// median, as a fraction of it: half the interquartile range. This is
    /// the "±" the report prints. A comparison can show a change of about
    /// twice this and no less.
    var spread: Double { (upperQuartile - lowerQuartile) / 2 / median }
}

private let clock = ContinuousClock()

/// Nanoseconds of the sample being taken that are not to be counted: see
/// `offTheClock(_:)`. Only the thread taking the sample touches it.
nonisolated(unsafe) private var uncounted: Double = 0

private func nanoseconds(_ duration: Duration) -> Double {
    let parts = duration.components
    return Double(parts.seconds) * 1e9 + Double(parts.attoseconds) / 1e9
}

/// Runs `work` with the clock stopped: the time it takes is left out of the
/// sample it is called from. For a benchmark of what one thread spends
/// where part of the scenario is waiting for others — the wait has to
/// happen for the scenario to go on, and is not what is being measured.
func offTheClock<Value>(_ work: () -> Value) -> Value {
    let start = clock.now
    let value = work()
    uncounted += nanoseconds(clock.now - start)
    return value
}

/// Runs `n` iterations and returns how long they took, in nanoseconds, with
/// the checksum they produced.
@inline(never)
private func time(_ benchmark: Benchmark, iterations n: Int) -> (nanoseconds: Double, checksum: Int) {
    uncounted = 0
    let start = clock.now
    let checksum = benchmark.run(n)
    let elapsed = clock.now - start
    blackHole(checksum)
    return (max(0, nanoseconds(elapsed) - uncounted), checksum)
}

/// What one round is asked to do: for each benchmark named, so many samples
/// of so many iterations.
struct RoundOrder: Codable {
    struct Item: Codable {
        let id: String
        let iterations: Int
        let samples: Int
    }

    /// "round 2/5", for the progress line.
    let title: String
    /// How long to keep the processor busy before the first sample, in
    /// nanoseconds.
    let settling: Double
    let items: [Item]
}

/// What one round found, in the order it was asked.
struct RoundResult: Codable {
    struct Item: Codable {
        let id: String
        /// Nanoseconds per iteration, one value per sample.
        let samples: [Double]
        /// The checksum of the first batch, and whether the others matched.
        let checksum: Int
        let consistent: Bool
    }

    let items: [Item]
}

/// Takes one round's samples in this process.
///
/// The round opens with work that is thrown away: a process that has just
/// started runs slower for its first tenth of a second or so — it has yet to
/// be given a fast core at full speed — and whichever benchmark came first
/// would be charged for that. Then, each time a benchmark's turn comes, one
/// batch is run and thrown away first, so that caches, branch predictors
/// and allocator are in the state they will be in for the samples that
/// follow.
func runRound(_ order: RoundOrder, among benchmarks: [Benchmark], progress: (String) -> Void) -> RoundResult {
    let byID = Dictionary(benchmarks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    if let first = order.items.first, let benchmark = byID[first.id] {
        progress("\(order.title)  settling")
        var spent = 0.0
        while spent < order.settling { spent += time(benchmark, iterations: first.iterations).nanoseconds }
    }
    var items: [RoundResult.Item] = []
    for (index, item) in order.items.enumerated() {
        guard let benchmark = byID[item.id] else { continue }
        progress("\(order.title)  \(index + 1)/\(order.items.count)  \(item.id)")
        let warmUp = time(benchmark, iterations: item.iterations)
        var samples: [Double] = []
        var consistent = true
        for _ in 0..<item.samples {
            let sample = time(benchmark, iterations: item.iterations)
            samples.append(sample.nanoseconds / Double(item.iterations))
            if benchmark.repeatable, sample.checksum != warmUp.checksum { consistent = false }
        }
        items.append(.init(id: item.id, samples: samples, checksum: warmUp.checksum, consistent: consistent))
    }
    return RoundResult(items: items)
}

/// Times every benchmark.
///
/// **Calibration.** For each benchmark the iteration count is raised until
/// one batch takes about `sampleMilliseconds`: long enough that reading the
/// clock twice is lost in the noise, short enough that the machine's state
/// does not drift within a sample. Every sample of that benchmark then uses
/// that count. A benchmark whose single iteration takes longer than that
/// runs one iteration a sample.
///
/// **Rounds.** The samples are not taken one benchmark after another. The
/// suite is gone through `rounds` times, each benchmark giving a share of
/// its samples on each pass. A machine has episodes lasting a few hundred
/// milliseconds in which everything runs half again as slow — another
/// process waking up, the thread moved to a slower core — and such an
/// episode covers most of the samples of whichever benchmark is running if
/// they are all taken in one go. Spread over rounds seconds apart, it can
/// spoil a few samples of a few benchmarks, and the median steps over them.
///
/// **A process per round.** `inFreshProcess` takes a round's samples in a
/// newly started copy of the program and hands them back; `nil` takes them
/// here. Where a process's memory happens to land — which pages, which
/// cache lines — moves some benchmarks by several percent for the whole
/// life of that process, and no number of samples taken inside it can show
/// that: they all agree with each other and disagree with the next launch.
/// With every round in a process of its own, that difference is in the
/// samples, where the spread reports it and a comparison allows for it.
func measure(
    _ benchmarks: [Benchmark],
    options: Options,
    inFreshProcess: ((RoundOrder) -> RoundResult)? = nil,
    progress: (String) -> Void
) -> [Measurement] {
    let target = options.sampleMilliseconds * 1e6

    var iterations: [Int] = []
    for (index, benchmark) in benchmarks.enumerated() {
        progress("calibrating \(index + 1)/\(benchmarks.count)  \(benchmark.id)")
        var count = 1
        var elapsed = time(benchmark, iterations: count).nanoseconds
        while elapsed < target / 2, count < 1 << 40 {
            // Aim at the target, but never grow more than a hundredfold on
            // the word of one short, noisy batch.
            let growth = Swift.min(100, Swift.max(2, target / Swift.max(elapsed, 1)))
            count = Int((Double(count) * growth).rounded(.up))
            elapsed = time(benchmark, iterations: count).nanoseconds
        }
        count = Int((Double(count) * target / elapsed).rounded())
        iterations.append(Swift.max(1, benchmark.minimumIterations, count))
    }

    let rounds = Swift.max(1, Swift.min(options.rounds, options.samples))
    var samples = [[Double]](repeating: [], count: benchmarks.count)
    var checksums = [Int?](repeating: nil, count: benchmarks.count)
    var deterministic = [Bool](repeating: true, count: benchmarks.count)
    let position = Dictionary(benchmarks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })

    for round in 0..<rounds {
        // Earlier rounds take the remainder, so the total is exact.
        let share = (options.samples - round + rounds - 1) / rounds
        let order = RoundOrder(
            title: "round \(round + 1)/\(rounds)",
            settling: target * 20,
            items: benchmarks.indices.map { .init(id: benchmarks[$0].id, iterations: iterations[$0], samples: share) }
        )
        progress(order.title)
        let result = inFreshProcess?(order) ?? runRound(order, among: benchmarks, progress: progress)
        for item in result.items {
            guard let index = position[item.id] else { continue }
            samples[index] += item.samples
            guard benchmarks[index].repeatable else { continue }
            // The same work in every sample of every round, whichever
            // process took it.
            if !item.consistent || checksums[index].map({ $0 != item.checksum }) ?? false { deterministic[index] = false }
            checksums[index] = checksums[index] ?? item.checksum
        }
    }

    return benchmarks.indices.map { index in
        let benchmark = benchmarks[index]
        progress("counting nodes \(index + 1)/\(benchmarks.count)  \(benchmark.id)")
        return Measurement(
            id: benchmark.id,
            group: benchmark.group,
            name: benchmark.name,
            variant: benchmark.variant,
            unit: benchmark.unit,
            iterations: iterations[index],
            samples: samples[index],
            deterministic: deterministic[index],
            expansions: benchmark.expansions?()
        )
    }
}

// MARK: - A generator that gives the same numbers every time

/// SplitMix64. Every scenario is built from a fixed seed, so the suite times
/// the same work on every run and on every machine.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
