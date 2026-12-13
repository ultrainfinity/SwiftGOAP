import Foundation

// MARK: - Where the numbers come from

/// The conditions a run was made under. Numbers mean little without them.
struct Environment: Codable {
    let date: String
    /// The name given with `--label`, if any.
    var label: String?
    let libraryCommit: String
    let compiler: String
    let build: String
    let operatingSystem: String
    let architecture: String
    let processor: String
    let cores: Int
    /// "fixed seed" or "random seed": see `--random-hashing`.
    let hashing: String
    let samples: Int
    let rounds: Int
    let sampleMilliseconds: Double
    /// Whether each round ran in a process of its own.
    var processPerRound: Bool?

    static func current(options: Options, processPerRound: Bool) -> Environment {
        Environment(
            date: ISO8601DateFormatter().string(from: Date()),
            label: options.label,
            libraryCommit: readLibraryCommit(),
            compiler: compilerVersion,
            build: isDebugBuild ? "debug" : "release",
            operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
            architecture: targetArchitecture,
            processor: processorName(),
            cores: ProcessInfo.processInfo.activeProcessorCount,
            hashing: ProcessInfo.processInfo.environment["SWIFT_DETERMINISTIC_HASHING"] == nil
                ? "random seed" : "fixed seed",
            samples: options.samples,
            rounds: Swift.max(1, Swift.min(options.rounds, options.samples)),
            sampleMilliseconds: options.sampleMilliseconds,
            processPerRound: processPerRound
        )
    }
}

/// Whether this binary was built without optimisation. Timings from such a
/// build say nothing about a shipped one.
let isDebugBuild: Bool = {
    var debug = false
    assert({ debug = true; return true }())
    return debug
}()

private var compilerVersion: String {
    #if compiler(>=6.4)
    return "Swift 6.4 or newer"
    #elseif compiler(>=6.3)
    return "Swift 6.3"
    #elseif compiler(>=6.2)
    return "Swift 6.2"
    #elseif compiler(>=6.1)
    return "Swift 6.1"
    #elseif compiler(>=6.0)
    return "Swift 6.0"
    #elseif compiler(>=5.10)
    return "Swift 5.10"
    #else
    return "Swift 5.9"
    #endif
}

private var targetArchitecture: String {
    #if arch(arm64)
    return "arm64"
    #elseif arch(x86_64)
    return "x86_64"
    #else
    return "other"
    #endif
}

private func processorName() -> String {
    #if canImport(Darwin)
    var size = 0
    sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
    guard size > 0 else { return "unknown" }
    var buffer = [CChar](repeating: 0, count: size)
    sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0)
    return String(cString: buffer)
    #else
    guard let text = try? String(contentsOfFile: "/proc/cpuinfo", encoding: .utf8) else { return "unknown" }
    for line in text.split(separator: "\n") where line.hasPrefix("model name") {
        if let value = line.split(separator: ":").last {
            return value.trimmingCharacters(in: .whitespaces)
        }
    }
    return "unknown"
    #endif
}

/// What `git` prints for `arguments` in `directory`, or `nil` when it cannot
/// be asked.
private func git(_ arguments: [String], in directory: URL) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["git", "-C", directory.path] + arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return nil }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return nil }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

/// The commit of the library the suite was built against, asked of the
/// repository this file sits in, with a note when the working tree holds
/// changes that commit does not. "unknown" where there is no repository.
private func readLibraryCommit(file: String = #filePath) -> String {
    // …/Benchmarks/Sources/SwiftGOAPBenchmarks/Report.swift
    var root = URL(fileURLWithPath: file)
    for _ in 0..<4 { root.deleteLastPathComponent() }
    guard let commit = git(["rev-parse", "--short=12", "HEAD"], in: root), !commit.isEmpty else {
        return "unknown"
    }
    let changes = git(["status", "--porcelain"], in: root) ?? ""
    return changes.isEmpty ? commit : commit + " with uncommitted changes"
}

// MARK: - A run, as it is saved and compared

struct Run: Codable {
    let environment: Environment
    let measurements: [Measurement]
}

func save(_ run: Run, to path: String) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(run).write(to: URL(fileURLWithPath: path))
}

func loadRun(from path: String) throws -> Run {
    try JSONDecoder().decode(Run.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
}

// MARK: - Formatting

/// A duration in nanoseconds, to three significant digits in the unit that
/// suits it.
func formatted(nanoseconds ns: Double) -> String {
    guard ns.isFinite else { return "—" }
    func digits(_ value: Double) -> String {
        if value < 10 { return String(format: "%.2f", value) }
        if value < 100 { return String(format: "%.1f", value) }
        return String(format: "%.0f", value)
    }
    if ns < 1_000 { return digits(ns) + " ns" }
    if ns < 1_000_000 { return digits(ns / 1_000) + " µs" }
    if ns < 1_000_000_000 { return digits(ns / 1_000_000) + " ms" }
    return digits(ns / 1_000_000_000) + " s"
}

func formatted(perSecond rate: Double) -> String {
    guard rate.isFinite else { return "—" }
    if rate >= 1e9 { return String(format: "%.2fG", rate / 1e9) }
    if rate >= 1e6 { return String(format: "%.1fM", rate / 1e6) }
    if rate >= 1e3 { return String(format: "%.1fK", rate / 1e3) }
    return String(format: "%.0f", rate)
}

private enum Alignment { case left, right }

/// Pads `text` to `width` columns. Width is counted in characters, which is
/// right for everything printed here.
private func cell(_ text: String, _ width: Int, _ alignment: Alignment = .right) -> String {
    let padding = String(repeating: " ", count: Swift.max(0, width - text.count))
    return alignment == .left ? text + padding : padding + text
}

// MARK: - The report

func printHeader(_ environment: Environment) {
    print("SwiftGOAP benchmarks")
    if let label = environment.label { print("  label       \(label)") }
    print("  library     \(environment.libraryCommit)")
    print("  build       \(environment.build), \(environment.compiler)")
    print("  machine     \(environment.processor), \(environment.cores) cores, \(environment.architecture)")
    print("  system      \(environment.operatingSystem)")
    print("  hashing     \(environment.hashing)")
    print(
        "  method      median of \(environment.samples) samples of "
            + "\(String(format: "%g", environment.sampleMilliseconds)) ms each, taken in "
            + "\(environment.rounds) rounds over the whole suite, "
            + (environment.processPerRound == true ? "each round in a process of its own" : "all in one process")
    )
    if environment.build == "debug" {
        print()
        print("  This is a debug build: the numbers say nothing about a shipped one.")
    }
}

func printReport(_ measurements: [Measurement], registry: Registry) {
    // Saved results may hold groups this version of the suite no longer has.
    var groups = registry.groups
    for row in measurements where !groups.contains(row.group) { groups.append(row.group) }
    for group in groups {
        let rows = measurements.filter { $0.group == group }
        guard !rows.isEmpty else { continue }
        // Each section is as wide as its own names need.
        let nameWidth = (rows.map { $0.name.count }.max() ?? 0) + 2
        let variantWidth = (rows.compactMap { $0.variant?.count }.max() ?? 0) + 2
        let showsNodes = rows.contains { ($0.expansions ?? 0) > 0 }
        print()
        print("## \(group)" + (registry.descriptions[group].map { " — \($0)" } ?? ""))
        print()
        print(
            cell("benchmark", nameWidth, .left) + cell("", variantWidth, .left)
                + cell("median", 11) + cell("fastest", 11) + cell("spread", 9)
                + cell("per second", 12) + (showsNodes ? cell("per node", 11) : "") + cell("ratio", 9)
        )
        print(String(repeating: "-", count: nameWidth + variantWidth + 52 + (showsNodes ? 11 : 0)))

        var previousName: String?
        for row in rows {
            // The first flavour of a benchmark is what the others are
            // compared with.
            let reference = rows.first { $0.name == row.name }
            var ratio = ""
            if let reference, reference.id != row.id {
                let value = row.median / reference.median
                ratio = String(format: value < 10 ? "%.2f×" : value < 100 ? "%.1f×" : "%.0f×", value)
            }
            var perNode = ""
            if let nodes = row.expansions, nodes > 0 {
                perNode = formatted(nanoseconds: row.median / Double(nodes))
            }
            var flags = row.deterministic ? "" : "  results differ between samples"
            // Too wobbly to show a small difference; run again on a quieter machine.
            if row.spread > noisySpread { flags += "  noisy" }
            print(
                cell(row.name == previousName ? "" : row.name, nameWidth, .left)
                    + cell(row.variant ?? "", variantWidth, .left)
                    + cell(formatted(nanoseconds: row.median), 11)
                    + cell(formatted(nanoseconds: row.minimum), 11)
                    + cell(String(format: "±%.1f%%", row.spread * 100), 9)
                    + cell(formatted(perSecond: 1e9 / row.median) + "/s", 12)
                    + (showsNodes ? cell(perNode, 11) : "")
                    + cell(ratio, 9)
                    + flags
            )
            previousName = row.name
        }
    }
    print()
    print("median and fastest are per iteration. spread is how far the middle half of the samples")
    print("reaches either side of the median. per node is the median over the search nodes one")
    print("iteration expands. ratio is against the first flavour of the same benchmark.")
}

/// A row whose samples wobble by more than this either side of the median
/// is marked `noisy`: it cannot show a change smaller than twice as much.
let noisySpread = 0.05

// MARK: - Comparing two runs

/// What a comparison says of one benchmark.
enum Verdict: String {
    case slower, faster
    /// The median moved by more than the threshold, but the samples of the
    /// two runs overlap: it may be a change and may be noise.
    case unclear
    case unchanged
}

/// The empty loop moving by more than this many percent between two runs
/// says the machine changed, not the code.
let driftPercent = 3.0

/// Fewer samples than this on either side and the quartiles the verdict
/// rests on are a matter of two or three values: no change is called.
let minimumSamplesToCompare = 10

/// Whether `now` differs from `before`.
///
/// Three things have to hold for a change to be called.
///
/// The median has to move by more than the threshold: two runs of the same
/// code differ by a few percent for reasons no amount of sampling removes.
///
/// The middle halves of the two sets of samples must not overlap: the slower
/// run's lower quartile has to lie above the faster run's upper quartile.
/// That is a statement about the samples themselves, so a noisy benchmark
/// has to move further than a quiet one.
///
/// And the fast end of the samples has to have moved the same way, by more
/// than the threshold as well. Some benchmarks have two speeds and spend a
/// run mostly at one or mostly at the other, for reasons of their own; that
/// moves the median and the quartiles from run to run and leaves the fast
/// end where it was. Code that got slower is slower at its fastest too.
///
/// A median that moved without the other two holding is reported as
/// unclear, not as unchanged.
func verdict(before: Measurement, now: Measurement, thresholdPercent: Double) -> Verdict {
    let change = (now.median - before.median) / before.median
    guard change.isFinite, abs(change) * 100 > thresholdPercent else { return .unchanged }
    guard Swift.min(before.samples.count, now.samples.count) >= minimumSamplesToCompare else { return .unclear }
    let fastEnd = (now.fastEnd - before.fastEnd) / before.fastEnd * 100
    if change > 0 {
        return now.lowerQuartile > before.upperQuartile && fastEnd > thresholdPercent ? .slower : .unclear
    }
    return now.upperQuartile < before.lowerQuartile && fastEnd < -thresholdPercent ? .faster : .unclear
}

struct Comparison {
    struct Row {
        let before: Measurement
        let now: Measurement
        let verdict: Verdict
        var change: Double { (now.median - before.median) / before.median }
    }

    let rows: [Row]
    /// Benchmarks the baseline does not have.
    let added: [String]
    /// Benchmarks only the baseline has.
    let removed: [String]

    func count(_ verdict: Verdict) -> Int { rows.filter { $0.verdict == verdict }.count }
}

func compare(baseline: Run, current: Run, thresholdPercent: Double) -> Comparison {
    // A file put together by hand may name a benchmark twice; the first wins.
    let old = Dictionary(baseline.measurements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var rows: [Comparison.Row] = []
    var added: [String] = []
    for row in current.measurements {
        guard let before = old[row.id] else {
            added.append(row.id)
            continue
        }
        rows.append(.init(before: before, now: row, verdict: verdict(before: before, now: row, thresholdPercent: thresholdPercent)))
    }
    let present = Set(current.measurements.map(\.id))
    return Comparison(rows: rows, added: added, removed: old.keys.filter { !present.contains($0) }.sorted())
}

/// The ways the conditions of two runs differ, each as a phrase.
func differences(between baseline: Environment, and current: Environment) -> [String] {
    var found: [String] = []
    func note(_ name: String, _ before: String, _ now: String) {
        if before != now { found.append("\(name) (\(before), now \(now))") }
    }
    note("machine", baseline.processor, current.processor)
    note("build", baseline.build, current.build)
    note("compiler", baseline.compiler, current.compiler)
    note("hashing", baseline.hashing, current.hashing)
    note("samples", String(baseline.samples), String(current.samples))
    note("sample length", String(format: "%g ms", baseline.sampleMilliseconds), String(format: "%g ms", current.sampleMilliseconds))
    note("rounds", String(baseline.rounds), String(current.rounds))
    func processes(_ environment: Environment) -> String {
        environment.processPerRound == true ? "one a round" : "one"
    }
    note("processes", processes(baseline), processes(current))
    return found
}

private func title(of environment: Environment) -> String {
    (environment.label.map { "\"\($0)\", " } ?? "") + "\(environment.libraryCommit), \(environment.date)"
}

func printComparison(
    _ comparison: Comparison,
    baseline: Run,
    current: Run,
    thresholdPercent: Double,
    listsRemoved: Bool = true
) {
    let nameWidth = Swift.max(40, (comparison.rows.map { $0.now.id.count }.max() ?? 0) + 2)

    print()
    print("## against the baseline")
    print("   baseline: \(title(of: baseline.environment))")
    print("   now:      \(title(of: current.environment))")
    let differing = differences(between: baseline.environment, and: current.environment)
    if !differing.isEmpty {
        print("   The two runs were made under different conditions: " + differing.joined(separator: "; ") + ".")
    }
    // The empty loop does not depend on the library. If it moved, the
    // machine was not in the same state for the two runs — something else
    // was running, or the processor was held back — and every difference
    // below has that in it.
    if let loop = comparison.rows.first(where: { $0.now.group == "harness" }), abs(loop.change) * 100 > driftPercent {
        print(
            "   The empty loop itself ran \(String(format: "%+.1f%%", loop.change * 100)), and it does not depend on "
                + "the library: the machine was not in the same state for the two runs. Measure both again."
        )
    }
    let fewest = (baseline.measurements + current.measurements).map(\.samples.count).min() ?? 0
    if fewest < minimumSamplesToCompare {
        print(
            "   Too few samples to call a change (\(fewest), where \(minimumSamplesToCompare) are needed): "
                + "a difference above the threshold is listed as unclear."
        )
    }
    print()
    print(cell("benchmark", nameWidth, .left) + cell("baseline", 11) + cell("now", 11) + cell("change", 10) + "  ")
    print(String(repeating: "-", count: nameWidth + 46))

    for row in comparison.rows {
        print(
            cell(row.now.id, nameWidth, .left)
                + cell(formatted(nanoseconds: row.before.median), 11)
                + cell(formatted(nanoseconds: row.now.median), 11)
                + cell(String(format: "%+.1f%%", row.change * 100), 10)
                + "  " + (row.verdict == .unchanged ? "" : row.verdict.rawValue)
        )
    }
    let threshold = String(format: "%g", thresholdPercent)
    print()
    print(
        "\(comparison.count(.slower)) slower, \(comparison.count(.faster)) faster, "
            + "\(comparison.count(.unclear)) unclear, \(comparison.count(.unchanged)) unchanged"
    )
    print("slower, faster: the median and the fastest tenth of the samples both moved more than \(threshold)%, and the")
    print("middle halves of the two runs' samples do not overlap. unclear: the median moved that much without")
    print("the rest; measure both again.")
    if !comparison.added.isEmpty {
        print("not in the baseline: " + comparison.added.joined(separator: ", "))
    }
    if listsRemoved, !comparison.removed.isEmpty {
        print("in the baseline only: " + comparison.removed.joined(separator: ", "))
    }
}
