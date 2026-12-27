import Foundation

// The SwiftGOAP benchmark suite.
//
//     swift run -c release --package-path Benchmarks
//     swift run -c release --package-path Benchmarks SwiftGOAPBenchmarks --help

let usage = """
    usage: SwiftGOAPBenchmarks [options]

      --filter <text>         run only benchmarks whose name contains <text>
                              (may be given more than once)
      --list                  list the benchmarks and exit
      --samples <n>           samples per benchmark (default 30)
      --sample-ms <n>         how long each sample runs, in milliseconds (default 10)
      --rounds <n>            passes over the suite the samples are spread across, each
                              in a newly started process (default 5)
      --one-process           take every round in this process: for a profiler or debugger
      --quick                 6 samples of 5 ms in 2 rounds: a look, not a measurement
      --label <text>          a name for this run, saved with it ("before", "cross-module")
      --json <file>           also write the results to <file>
      --compare <file>        compare with results written earlier by --json
      --results <file>        report the results in <file> instead of measuring; with
                              --compare, compares two saved runs
      --threshold <percent>   smallest change --compare reports (default 5)
      --fail-on-regression    with --compare, exit with status 1 if anything got slower
      --smoke                 check every scenario, run it once, and try the measuring
                              and comparing code on a few; no timings are reported
      --counters              print what the scenarios do, counted (nodes expanded, cache
                              hits, searches an agent makes), and time nothing
      --check-counters <file> compare those counts with <file> and exit with status 1 if
                              any differs; may be given together with --smoke
      --write-counters <file> write those counts to <file>
      --random-hashing        keep Swift's per-process hash seed (see below)
      --allow-debug           time a debug build anyway
      --help                  show this text

    Build with -c release. To see what a client built with cross-module
    optimization gets, add -Xswiftc -cross-module-optimization to the build,
    and --label the run: nothing in the binary says how it was built.

    A comparison calls a benchmark slower or faster when its median and the
    fastest tenth of its samples both moved more than the threshold and the
    middle halves of the two runs' samples do not overlap; a median that
    moved without the rest is listed as unclear. It needs at least 10
    samples in each run.

    Swift seeds its hash tables differently in every process, which lays out
    every dictionary and set differently and moves the timings of a search by
    several percent from one launch to the next. The suite therefore restarts
    itself with SWIFT_DETERMINISTIC_HASHING=1, so that two runs of the same
    code agree. --random-hashing turns that off.

    The counts are another matter: they are the same on every machine, in a
    debug build and a release one, with either kind of hashing. A count that
    differs from the file means the library does different work, so the
    check wants every one equal — a search that got shorter included. Write
    the file afresh when the change is meant, and commit it with the change.
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("error: " + message + "\n").utf8))
    exit(2)
}

// A fixed hash seed, so that two runs measure the same layout of every hash
// table. The seed is read when the process starts, so setting it means
// starting again.
let hashingVariable = "SWIFT_DETERMINISTIC_HASHING"
if ProcessInfo.processInfo.environment[hashingVariable] == nil,
   !CommandLine.arguments.contains("--random-hashing"),
   let executable = Bundle.main.executablePath {
    setenv(hashingVariable, "1", 1)
    let argv: [UnsafeMutablePointer<CChar>?] = CommandLine.arguments.map { strdup($0) } + [nil]
    execv(executable, argv)
    // Still here: the restart failed. Carry on with the seed there is; the
    // report says which kind of run it was.
    unsetenv(hashingVariable)
}

var options = Options()
/// Started by another copy of the program to take one round: see Workers.swift.
var isWorker = false
var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    func value() -> String {
        guard !arguments.isEmpty else { fail("\(argument) needs a value") }
        return arguments.removeFirst()
    }
    switch argument {
    case "--filter": options.filters.append(value())
    case "--list": options.list = true
    case "--samples":
        guard let count = Int(value()), count > 0 else { fail("--samples needs a positive number") }
        options.samples = count
    case "--sample-ms":
        guard let milliseconds = Double(value()), milliseconds > 0 else { fail("--sample-ms needs a positive number") }
        options.sampleMilliseconds = milliseconds
    case "--rounds":
        guard let count = Int(value()), count > 0 else { fail("--rounds needs a positive number") }
        options.rounds = count
    case "--quick":
        options.samples = 6
        options.sampleMilliseconds = 5
        options.rounds = 2
    case "--label": options.label = value()
    case "--json": options.jsonPath = value()
    case "--compare": options.comparePath = value()
    case "--results": options.resultsPath = value()
    case "--threshold":
        guard let percent = Double(value()), percent >= 0 else { fail("--threshold needs a number") }
        options.thresholdPercent = percent
    case "--fail-on-regression": options.failOnRegression = true
    case "--smoke": options.smoke = true
    case "--counters": options.printCounters = true
    case "--check-counters": options.checkCountersPath = value()
    case "--write-counters": options.writeCountersPath = value()
    case "--allow-debug": options.allowDebug = true
    case "--random-hashing": break
    case "--one-process": options.oneProcess = true
    case workerFlag: isWorker = true
    case "--help", "-h":
        print(usage)
        exit(0)
    default:
        fail("unknown option \(argument)\n\n\(usage)")
    }
}

// Ask for the fast cores. On a machine with two kinds of core an unmarked
// command-line process may be put on the slow kind for a while, which shows
// up as a benchmark running half again as slow for no reason of its own.
#if canImport(Darwin)
pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
#endif

var registry = Registry()
addHarnessBenchmarks(to: &registry)
addPrimitiveBenchmarks(to: &registry)
addPlanningBenchmarks(to: &registry)
addSelectionBenchmarks(to: &registry)
addHierarchyBenchmarks(to: &registry)
addFollowingBenchmarks(to: &registry)
addAgentBenchmarks(to: &registry)
addCrowdBenchmarks(to: &registry)
addSchedulerBenchmarks(to: &registry)
addSharedListBenchmarks(to: &registry)

// Progress goes to stderr, and only to a terminal, so that stdout holds the
// report alone and a log holds no control characters.
let showsProgress = isatty(fileno(stderr)) != 0
let progress: (String) -> Void = { message in
    if showsProgress { FileHandle.standardError.write(Data("\r\(message)\u{1B}[K".utf8)) }
}

if isWorker { serveAsWorker(among: registry.benchmarks, progress: progress) }

/// Takes a round in a newly started copy of this program, or `nil` when
/// rounds are to be taken here.
let inFreshProcess: ((RoundOrder) -> RoundResult)? = {
    guard !options.oneProcess, let executable = Bundle.main.executablePath else { return nil }
    let passedOn = CommandLine.arguments.contains("--random-hashing") ? ["--random-hashing"] : []
    return { order in
        switch runInFreshProcess(order, executable: executable, arguments: passedOn) {
        case .success(let result): return result
        case .failure(let failure):
            fail(failure.message + " (--one-process takes every round in this process instead)")
        }
    }
}()

func matches(_ id: String) -> Bool {
    options.filters.isEmpty || options.filters.contains { id.localizedCaseInsensitiveContains($0) }
}

let selected = registry.benchmarks.filter { matches($0.id) }
guard !selected.isEmpty || options.resultsPath != nil else { fail("no benchmark matches \(options.filters)") }

if options.list {
    for benchmark in selected { print(benchmark.id) }
    exit(0)
}

func load(_ path: String, as role: String) -> Run {
    do {
        return try loadRun(from: path)
    } catch {
        fail("could not read the \(role) \(path): \(error.localizedDescription)")
    }
}

/// Prints the comparison and leaves with status 1 if it was asked to fail
/// on a regression and there is one.
func report(_ run: Run, against baseline: Run) {
    let comparison = compare(baseline: baseline, current: run, thresholdPercent: options.thresholdPercent)
    printComparison(
        comparison, baseline: baseline, current: run,
        thresholdPercent: options.thresholdPercent,
        // With a filter most of the baseline is absent on purpose.
        listsRemoved: options.filters.isEmpty
    )
    if comparison.count(.slower) > 0 && options.failOnRegression { exit(1) }
}

func requireEnoughSamples(_ count: Int, in what: String) {
    if options.failOnRegression && count < minimumSamplesToCompare {
        fail("--fail-on-regression needs at least \(minimumSamplesToCompare) samples; \(what) has \(count)")
    }
}

// Read the baseline before spending a minute measuring: a path that is
// wrong should say so now.
var baseline: Run?
if let path = options.comparePath {
    let run = load(path, as: "baseline")
    requireEnoughSamples(run.measurements.map(\.samples.count).min() ?? 0, in: "the baseline")
    baseline = run
}

// Saved results, reported or compared without measuring anything.
if let path = options.resultsPath {
    let saved = load(path, as: "results")
    let run = Run(environment: saved.environment, measurements: saved.measurements.filter { matches($0.id) })
    guard !run.measurements.isEmpty else { fail("no benchmark in \(path) matches \(options.filters)") }
    requireEnoughSamples(run.measurements.map(\.samples.count).min() ?? 0, in: path)
    printHeader(run.environment)
    printReport(run.measurements, registry: registry)
    if let baseline { report(run, against: baseline) }
    exit(0)
}

// Every scenario has to do what its name says before it is worth timing.
var broken: [String] = []
for benchmark in selected {
    if let problem = benchmark.check() { broken.append("\(benchmark.id): \(problem)") }
}
guard broken.isEmpty else {
    fail("these benchmarks do not measure what they claim to:\n  " + broken.joined(separator: "\n  "))
}

if options.wantsCounters {
    if options.writeCountersPath != nil && !options.filters.isEmpty {
        fail("--write-counters with --filter would leave every other benchmark out of the file")
    }
    // Read the file before counting: a path that is wrong should say so now.
    var expected: CounterSet?
    if let path = options.checkCountersPath {
        do {
            expected = try CounterSet(text: String(contentsOfFile: path, encoding: .utf8))
        } catch let error as CounterSet.Malformed {
            fail("\(path) is not a file of counts: \(error)")
        } catch {
            fail("could not read the counts in \(path): \(error.localizedDescription)")
        }
    }

    let counted = CounterSet.take(from: selected, progress: progress)
    if showsProgress { FileHandle.standardError.write(Data("\r\u{1B}[K".utf8)) }
    guard !counted.entries.isEmpty else { fail("none of the benchmarks selected has anything counted") }

    if options.printCounters { print(counted.text, terminator: "") }
    if let path = options.writeCountersPath {
        do {
            try counted.text.write(toFile: path, atomically: true, encoding: .utf8)
            print("\(counted.total) counts of \(counted.entries.count) benchmarks written to \(path)")
        } catch {
            fail("could not write \(path): \(error.localizedDescription)")
        }
    }
    if let path = options.checkCountersPath, let expected {
        let differences = counted.differences(from: expected, listsRemoved: options.filters.isEmpty)
        guard differences.isEmpty else {
            print("""
                The scenarios no longer do the work recorded in \(path):

                \(describe(differences))

                These counts do not depend on the machine or the build, so the library does
                different work than it did. If that is what the change is for, write the file
                afresh and commit it with the change:

                  swift run --package-path Benchmarks SwiftGOAPBenchmarks --write-counters \(path)
                """)
            exit(1)
        }
        print("\(counted.total) counts of \(counted.entries.count) benchmarks are as \(path) has them.")
    }
    if !options.smoke { exit(0) }
}

if options.smoke {
    for benchmark in selected { blackHole(benchmark.run(1)) }
    if let problem = counterSelfTest() { fail("the code that compares counts is broken: \(problem)") }
    // The timing, saving and comparing code, which nothing above reaches.
    if let problem = selfTest(on: Array(registry.benchmarks.prefix(3)), inFreshProcess: inFreshProcess) {
        fail("the measuring code is broken: \(problem)")
    }
    print("\(selected.count) benchmarks checked and run once; measuring and comparing checked.")
    exit(0)
}

if isDebugBuild && !options.allowDebug {
    fail("""
        this is a debug build, whose timings say nothing about a shipped one. Build with
          swift run -c release --package-path Benchmarks
        or pass --allow-debug to time it anyway, or --smoke to just check that everything runs.
        """)
}

requireEnoughSamples(options.samples, in: "this run")

// The same for the file the results go to: find out now that it cannot be
// written, not after the run.
if let path = options.jsonPath {
    let url = URL(fileURLWithPath: path)
    var isDirectory: ObjCBool = false
    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
        fail("cannot write the results to \(path): it is a directory")
    }
    let directory = url.deletingLastPathComponent().path
    guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory), isDirectory.boolValue,
          FileManager.default.isWritableFile(atPath: directory) else {
        fail("cannot write the results to \(path): \(directory) is not a directory that can be written to")
    }
}

let environment = Environment.current(options: options, processPerRound: inFreshProcess != nil)
printHeader(environment)

let measurements = measure(selected, options: options, inFreshProcess: inFreshProcess, progress: progress)
if showsProgress { FileHandle.standardError.write(Data("\r\u{1B}[K".utf8)) }

printReport(measurements, registry: registry)

let run = Run(environment: environment, measurements: measurements)
if let path = options.jsonPath {
    do {
        try save(run, to: path)
        print("\nresults written to \(path)")
    } catch {
        fail("could not write \(path): \(error.localizedDescription)")
    }
}

if let baseline { report(run, against: baseline) }
