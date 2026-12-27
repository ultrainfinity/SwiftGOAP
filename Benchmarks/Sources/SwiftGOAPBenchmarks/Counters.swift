import Foundation
import SwiftGOAP

// Counts of what the scenarios do, kept in a file and compared with it.
//
// A timing says how long the work took on one machine on one afternoon. A
// count says what the work was: how many nodes a search expanded, how often
// a cache answered, how many times an agent searched. Counts come out the
// same on every machine, in a debug build and a release one, so they can be
// checked where timings cannot be trusted — on a shared CI runner — and a
// change that makes a search visit twice the nodes is caught there, exactly,
// instead of being lost in a runner's noise.

// MARK: - Counts

/// One count of a scenario: what was counted and what it came to.
struct Count: Equatable {
    let name: String
    let value: Int

    init(_ name: String, _ value: Int) {
        precondition(
            !name.isEmpty && !name.contains(where: \.isWhitespace),
            "a count's name is one word, since the file it is saved in is split on spaces: \"\(name)\""
        )
        self.name = name
        self.value = value
    }
}

/// What one search did.
func counts<Action: GOAPAction>(of report: GOAPSearchReport<Action>) -> [Count] {
    let statistics = report.statistics
    return [
        // -1 where there is no plan, as the benchmarks' checksums have it.
        Count("steps", report.plan?.count ?? -1),
        Count("cost", report.plan?.totalCost ?? -1),
        Count("expandedNodes", statistics.expandedNodes),
        Count("generatedNodes", statistics.generatedNodes),
        Count("reachedStates", statistics.reachedStates),
        Count("reopenedNodes", statistics.reopenedNodes),
        Count("peakFrontier", statistics.peakFrontier),
    ]
}

/// What a set of searches did, added up.
struct SearchTally {
    private var plans = 0, unreachable = 0, gaveUp = 0
    private var steps = 0, cost = 0
    private var expanded = 0, generated = 0, reached = 0, reopened = 0

    mutating func add<Action: GOAPAction>(_ report: GOAPSearchReport<Action>) {
        switch report.result {
        case .success(let plan):
            plans += 1
            steps += plan.count
            cost += plan.totalCost
        case .failure(.unreachable): unreachable += 1
        // No benchmark gives its planner a time to keep or a reason to stop.
        case .failure(.nodeLimitReached), .failure(.timeLimitReached), .failure(.cancelled): gaveUp += 1
        }
        expanded += report.statistics.expandedNodes
        generated += report.statistics.generatedNodes
        reached += report.statistics.reachedStates
        reopened += report.statistics.reopenedNodes
    }

    var counts: [Count] {
        [
            Count("plans", plans), Count("unreachable", unreachable), Count("gaveUp", gaveUp),
            Count("steps", steps), Count("cost", cost),
            Count("expandedNodes", expanded), Count("generatedNodes", generated),
            Count("reachedStates", reached), Count("reopenedNodes", reopened),
        ]
    }
}

/// What a set of hierarchical plans came to. A hierarchical plan carries no
/// statistics of its searches, so this counts what was found: a change in
/// the plans shows here, a change in the work behind them in the timings.
struct HierarchyTally {
    private var plans = 0, failed = 0, steps = 0, cost = 0

    mutating func add<Primitive: GOAPAction>(_ result: Result<GOAPHierarchicalPlan<Primitive>, GOAPHierarchyError>) {
        switch result {
        case .success(let plan):
            let flat = plan.flattened
            plans += 1
            steps += flat.count
            cost += flat.totalCost
        case .failure:
            failed += 1
        }
    }

    var counts: [Count] {
        [Count("plans", plans), Count("failed", failed), Count("steps", steps), Count("cost", cost)]
    }
}

/// What a sub-plan cache was asked and how it answered.
func counts<Primitive: GOAPAction>(of statistics: GOAPSubPlanCache<Primitive>.Statistics) -> [Count] {
    [
        Count("cacheHits", statistics.hits),
        Count("cacheNegativeHits", statistics.negativeHits),
        Count("cacheMisses", statistics.misses),
        Count("cacheRejections", statistics.rejections),
        Count("cacheEvictions", statistics.evictions),
    ]
}

// MARK: - A set of them, and the file it is kept in

/// The counts of every benchmark that has any, in the order the benchmarks
/// are reported.
struct CounterSet: Equatable {
    struct Entry: Equatable {
        let id: String
        var counts: [Count]
    }

    var entries: [Entry]

    var total: Int { entries.reduce(0) { $0 + $1.counts.count } }

    /// Counts every benchmark that says how.
    static func take(from benchmarks: [Benchmark], progress: (String) -> Void = { _ in }) -> CounterSet {
        var entries: [Entry] = []
        for (index, benchmark) in benchmarks.enumerated() {
            guard let counters = benchmark.counters else { continue }
            progress("counting \(index + 1)/\(benchmarks.count)  \(benchmark.id)")
            entries.append(Entry(id: benchmark.id, counts: counters()))
        }
        return CounterSet(entries: entries)
    }

    static let header = """
        # What every benchmark's scenario does, counted: the nodes a search expands, the
        # answers a cache gives, the searches an agent makes. The counts depend on the
        # library's code and on nothing else — not the machine, not the build, not the
        # run — so a line that changes here is behaviour that changed. CI compares the
        # counts of every pull request with this file. To check, and to write it afresh
        # when a change is meant:
        #
        #     swift run --package-path Benchmarks SwiftGOAPBenchmarks --check-counters Benchmarks/counters.txt
        #     swift run --package-path Benchmarks SwiftGOAPBenchmarks --write-counters Benchmarks/counters.txt
        """

    /// The set as it is saved: a benchmark's name on a line of its own, its
    /// counts indented under it, one to a line. A plain format written and
    /// read here, so that the file reads the same whichever platform wrote
    /// it and a pull request shows a changed count as one changed line.
    var text: String {
        var lines = [CounterSet.header]
        for entry in entries {
            lines.append("")
            lines.append(entry.id)
            for count in entry.counts { lines.append("  \(count.name) \(count.value)") }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    struct Malformed: Error, CustomStringConvertible {
        let line: Int
        let problem: String
        var description: String { "line \(line): \(problem)" }
    }

    init(entries: [Entry]) { self.entries = entries }

    init(text: String) throws {
        var entries: [Entry] = []
        // Split on any line ending: a file checked out on Windows ends its
        // lines with \r\n, which Swift reads as one character, not as a \n.
        for (index, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let number = index + 1
            if line.allSatisfy(\.isWhitespace) || line.first == "#" { continue }
            guard line.first?.isWhitespace == true else {
                if entries.contains(where: { $0.id == line }) { throw Malformed(line: number, problem: "\"\(line)\" is listed twice") }
                entries.append(Entry(id: String(line), counts: []))
                continue
            }
            let words = line.split(whereSeparator: \.isWhitespace)
            guard words.count == 2, let value = Int(words[1]) else {
                throw Malformed(line: number, problem: "expected a name and a whole number, found \"\(line)\"")
            }
            guard !entries.isEmpty else { throw Malformed(line: number, problem: "a count before any benchmark's name") }
            let name = String(words[0])
            if entries[entries.count - 1].counts.contains(where: { $0.name == name }) {
                throw Malformed(line: number, problem: "\"\(name)\" is counted twice for one benchmark")
            }
            entries[entries.count - 1].counts.append(Count(name, value))
        }
        self.entries = entries
    }

    // MARK: Comparing

    enum Difference: Equatable, CustomStringConvertible {
        case changed(id: String, name: String, was: Int, now: Int)
        case countAdded(id: String, name: String, now: Int)
        case countRemoved(id: String, name: String, was: Int)
        case benchmarkAdded(id: String)
        case benchmarkRemoved(id: String)

        var id: String {
            switch self {
            case .changed(let id, _, _, _), .countAdded(let id, _, _), .countRemoved(let id, _, _),
                 .benchmarkAdded(let id), .benchmarkRemoved(let id):
                return id
            }
        }

        var description: String {
            switch self {
            case .changed(_, let name, let was, let now):
                let change = was == 0 ? "" : String(format: "  (%+.1f%%)", (Double(now) / Double(was) - 1) * 100)
                return "\(name): \(was) in the file, \(now) now\(change)"
            case .countAdded(_, let name, let now): return "\(name): not in the file, \(now) now"
            case .countRemoved(_, let name, let was): return "\(name): \(was) in the file, not counted now"
            case .benchmarkAdded: return "not in the file"
            case .benchmarkRemoved: return "in the file, but there is no such benchmark now"
            }
        }
    }

    /// Everything in which this set differs from `baseline`, in this set's
    /// order. Any difference counts, a count that went down as much as one
    /// that went up: fewer nodes expanded is good news, and still a change
    /// the file has to be told about. `listsRemoved` is false when only some
    /// of the benchmarks were counted, so that the rest are not called gone.
    func differences(from baseline: CounterSet, listsRemoved: Bool = true) -> [Difference] {
        var found: [Difference] = []
        let before = Dictionary(baseline.entries.map { ($0.id, $0.counts) }, uniquingKeysWith: { first, _ in first })
        for entry in entries {
            guard let old = before[entry.id] else {
                found.append(.benchmarkAdded(id: entry.id))
                continue
            }
            for count in entry.counts {
                guard let was = old.first(where: { $0.name == count.name }) else {
                    found.append(.countAdded(id: entry.id, name: count.name, now: count.value))
                    continue
                }
                if was.value != count.value {
                    found.append(.changed(id: entry.id, name: count.name, was: was.value, now: count.value))
                }
            }
            for was in old where !entry.counts.contains(where: { $0.name == was.name }) {
                found.append(.countRemoved(id: entry.id, name: was.name, was: was.value))
            }
        }
        if listsRemoved {
            for old in baseline.entries where !entries.contains(where: { $0.id == old.id }) {
                found.append(.benchmarkRemoved(id: old.id))
            }
        }
        return found
    }
}

/// The differences as they are shown: each benchmark's name once, what
/// changed in it indented under it.
func describe(_ differences: [CounterSet.Difference]) -> String {
    var lines: [String] = []
    var last: String?
    for difference in differences {
        if difference.id != last {
            lines.append("  \(difference.id)")
            last = difference.id
        }
        lines.append("      \(difference)")
    }
    return lines.joined(separator: "\n")
}

// MARK: - Checking the code above

/// Tries saving, reading back and comparing on a made-up set. Says what is
/// wrong, or `nil`. Run by `--smoke`: a comparison that stopped seeing
/// differences would otherwise report that every count matches, for ever.
func counterSelfTest() -> String? {
    let set = CounterSet(entries: [
        .init(id: "planning/chain (5 steps)/Boolean", counts: [Count("steps", 5), Count("expandedNodes", 5)]),
        .init(id: "goals/choose a goal/.maxUtility, priorities close: 8 searches", counts: [Count("searches", 8), Count("least", -1)]),
        .init(id: "crowd/one frame, every agent updated/100 agents", counts: [Count("searches", 0)]),
    ])
    guard let read = try? CounterSet(text: set.text), read == set else {
        return "a set of counts does not survive being saved and read back"
    }
    guard let windows = try? CounterSet(text: set.text.replacingOccurrences(of: "\n", with: "\r\n")), windows == set else {
        return "a file of counts with \\r\\n line endings is not read"
    }
    if !set.differences(from: read).isEmpty { return "a set of counts differs from itself" }

    var changed = set
    changed.entries[0].counts[1] = Count("expandedNodes", 4)
    let fewer = changed.differences(from: set)
    if fewer != [.changed(id: set.entries[0].id, name: "expandedNodes", was: 5, now: 4)] {
        return "a count that went down is not reported: \(fewer)"
    }
    if set.differences(from: changed) != [.changed(id: set.entries[0].id, name: "expandedNodes", was: 4, now: 5)] {
        return "a count that went up is not reported"
    }

    var renamed = set
    renamed.entries[2].counts = [Count("plans", 0)]
    if renamed.differences(from: set) != [
        .countAdded(id: set.entries[2].id, name: "plans", now: 0),
        .countRemoved(id: set.entries[2].id, name: "searches", was: 0),
    ] {
        return "a count that appeared, or one that went away, is not reported"
    }

    let shorter = CounterSet(entries: Array(set.entries.dropLast()))
    if set.differences(from: shorter) != [.benchmarkAdded(id: set.entries[2].id)] {
        return "a benchmark missing from the file is not reported"
    }
    if shorter.differences(from: set) != [.benchmarkRemoved(id: set.entries[2].id)] {
        return "a benchmark that is only in the file is not reported"
    }
    if !shorter.differences(from: set, listsRemoved: false).isEmpty {
        return "benchmarks left out by a filter are reported as gone"
    }

    for broken in ["  steps 5\n", "a\n  steps five\n", "a\n  steps 5 6\n", "a\n  steps 5\n  steps 6\n", "a\nb\na\n"] {
        if (try? CounterSet(text: broken)) != nil { return "a malformed file of counts is read without complaint: \(broken.debugDescription)" }
    }
    return nil
}
