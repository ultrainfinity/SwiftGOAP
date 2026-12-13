import Foundation

extension Measurement {
    /// The same measurement with every sample `factor` times as long, and
    /// only the first `count` samples kept.
    fileprivate func altered(by factor: Double = 1, keeping count: Int? = nil) -> Measurement {
        Measurement(
            id: id, group: group, name: name, variant: variant, unit: unit,
            iterations: iterations,
            samples: Array(samples.prefix(count ?? samples.count)).map { $0 * factor },
            deterministic: deterministic,
            expansions: expansions
        )
    }
}

/// Tries the parts of the suite that a run without timing never reaches —
/// measuring (in fresh processes, where the full run would use them),
/// saving, reading back, comparing — on `benchmarks`, with samples too short
/// to mean anything. Says what is wrong, or `nil`.
///
/// This is what lets `--smoke` vouch for the whole program in a debug build
/// in a few seconds: a comparison that stopped telling slower from faster
/// would otherwise pass every check there is.
func selfTest(on benchmarks: [Benchmark], inFreshProcess: ((RoundOrder) -> RoundResult)?) -> String? {
    var options = Options()
    options.samples = 12
    options.rounds = 3
    options.sampleMilliseconds = 0.2
    let measurements = measure(benchmarks, options: options, inFreshProcess: inFreshProcess) { _ in }
    guard measurements.count == benchmarks.count,
          measurements.allSatisfy({ $0.samples.count == options.samples && $0.median > 0 && $0.deterministic }) else {
        return "a measurement came back without its samples, or with results that differ"
    }

    let run = Run(
        environment: .current(options: options, processPerRound: inFreshProcess != nil),
        measurements: measurements
    )
    guard let data = try? JSONEncoder().encode(run),
          let read = try? JSONDecoder().decode(Run.self, from: data),
          read.measurements.map(\.samples) == measurements.map(\.samples) else {
        return "a run does not survive being saved and read back"
    }

    func verdicts(_ baseline: Run, _ current: Run) -> [Verdict] {
        compare(baseline: baseline, current: current, thresholdPercent: 5).rows.map(\.verdict)
    }
    func all(_ verdict: Verdict, _ found: [Verdict]) -> Bool {
        found.count == benchmarks.count && found.allSatisfy { $0 == verdict }
    }
    // A hundred times as long: no noise a machine can make hides that.
    let slowed = Run(environment: run.environment, measurements: measurements.map { $0.altered(by: 100) })
    let short = Run(environment: run.environment, measurements: slowed.measurements.map { $0.altered(keeping: 3) })

    if !all(.unchanged, verdicts(read, run)) { return "a run compared with itself is not unchanged" }
    if !all(.slower, verdicts(read, slowed)) { return "a run a hundred times slower is not called slower" }
    if !all(.faster, verdicts(slowed, read)) { return "a run a hundred times faster is not called faster" }
    if !all(.unclear, verdicts(read, short)) { return "a change is called on three samples" }
    return nil
}
