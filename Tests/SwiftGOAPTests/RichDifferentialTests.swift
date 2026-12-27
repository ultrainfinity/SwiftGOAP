import XCTest
@testable import SwiftGOAP

/// The library's `RichWorldState` against the reference implementation kept
/// in `Support/ReferenceRichWorldState.swift`: the same problems, drawn at
/// random from a fixed seed, must get the same answers from both — the same
/// plan through the same states at the same cost, found by expanding the
/// same number of nodes — and so must every single operation.
///
/// While the two are the same code this pins the harness. It earns its keep
/// when the library's state is rebuilt on other storage. What it was checked
/// against: some fifty ways of getting such a rebuild wrong — an unknown
/// fact read as false or as zero, an integer compared as a `Double`, text
/// compared by its bytes, a hash that goes stale — each made in the library
/// in turn, each required to fail a test here.
final class RichDifferentialTests: XCTestCase {

    // MARK: - Whole searches

    /// What a search found, in terms that do not depend on the state type.
    private struct Outcome: Equatable {
        var plan: [String]?
        var failure: GOAPSearchFailure?
        var cost: Int?
        var statistics: GOAPSearchStatistics
        var closest: [String]
        var remainingDistance: Int
        var inapplicableActions: [String]
        /// The facts of every state along the plan (or along the closest
        /// approach), by fact name.
        var trajectory: [[String: Exact]]
    }

    private func outcome<State: WorldState>(
        of report: GOAPSearchReport<BasicAction<State>>,
        values: (State) -> [String: StateValue]
    ) -> Outcome {
        Outcome(
            plan: report.plan?.actions.map(\.name),
            failure: report.failure,
            cost: report.plan?.totalCost,
            statistics: report.statistics,
            closest: report.closest.actions.map(\.name),
            remainingDistance: report.remainingDistance,
            inapplicableActions: report.inapplicableActions,
            trajectory: (report.plan ?? report.closest).states.map { exact(values($0)) }
        )
    }

    func testRandomProblemsGetTheSameAnswersFromBoth() {
        let fuzz = Fuzz(self, seed: 0x51C4_D1FF, cases: 600)
        var generator = fuzz.generator
        var plans = 0
        var steps = 0
        var longPlans = 0
        var unreachable = 0
        var gaveUp = 0
        var factsBeyondTheFirstWord = 0

        for index in 0..<fuzz.cases {
            fuzz.begin(index)
            let problem = MixedProblem.random(&generator)
            let reference = problem.reference
            let library = problem.library

            let expected = outcome(
                of: GOAPPlanner<ReferenceRichWorldState>(maxNodes: 300)
                    .search(from: reference.start, goal: reference.goal, actions: reference.actions),
                values: \.values
            )
            let found = outcome(
                of: GOAPPlanner<RichWorldState<MixedFact>>(maxNodes: 300)
                    .search(from: library.start, goal: library.goal, actions: library.actions),
                values: { MixedProblem.named($0.values) }
            )
            XCTAssertEqual(found, expected, "problem \(index)")

            switch expected.failure {
            case nil:
                // A goal that holds from the start takes no search.
                guard let plan = expected.plan, !plan.isEmpty else { break }
                plans += 1
                steps += plan.count
                if plan.count >= 3 { longPlans += 1 }
            case .unreachable?: unreachable += 1
            case .nodeLimitReached?, .timeLimitReached?, .cancelled?: gaveUp += 1
            }
            if problem.facts.contains(where: { $0 >= 64 }) { factsBeyondTheFirstWord += 1 }
        }
        fuzz.finish()
        if fuzz.isStandard {
            // The draw has to exercise all three endings, plans of some length,
            // and facts that do not fit a single 64-bit word. The floors are
            // well under what this seed gives, so another toolchain's way of
            // drawing numbers does not trip them.
            XCTAssertGreaterThan(plans, 60)
            XCTAssertGreaterThan(steps, 120)
            XCTAssertGreaterThan(longPlans, 10)
            XCTAssertGreaterThan(unreachable, 20)
            XCTAssertGreaterThan(gaveUp, 20)
            XCTAssertGreaterThan(factsBeyondTheFirstWord, 400)
        }
    }

    // MARK: - Single operations

    func testSingleOperationsAgree() {
        var generator = PropertyBasedTests.SplitMix64(state: 0x0DD_BA11)
        var satisfied = 0
        var unsatisfied = 0
        var unknownNumbers = 0

        for index in 0..<2_000 {
            let problem = MixedProblem.random(&generator)
            let reference = ReferenceRichWorldState(MixedProblem.keyed(problem.start))
            let library = RichWorldState(MixedProblem.typed(problem.start))
            XCTAssertEqual(exact(MixedProblem.named(library.values)), exact(reference.values), "start \(index)")
            unknownNumbers += problem.facts.filter { MixedProblem.kind(of: $0) == .number && problem.start[$0] == nil }.count

            // Every list of conditions the problem has, the goal's and each
            // step's, asked of the start and of what each step leaves.
            let questions = [problem.goal] + problem.steps.map(\.needs)
            func ask(_ library: RichWorldState<MixedFact>, _ reference: ReferenceRichWorldState, _ what: String) {
                for question in questions {
                    let conditions = MixedProblem.keyed(question)
                    let compiled = RichConditions(MixedProblem.typed(question))
                    XCTAssertEqual(library.satisfies(compiled), reference.satisfies(conditions), "satisfies, \(what)")
                    XCTAssertEqual(
                        library.heuristicDistance(to: compiled), reference.heuristicDistance(to: conditions),
                        "heuristicDistance, \(what)"
                    )
                    if reference.satisfies(conditions) { satisfied += 1 } else { unsatisfied += 1 }
                }
            }
            ask(library, reference, "start \(index)")

            for step in problem.steps {
                let effects = MixedProblem.keyed(step.gives)
                let compiled = RichEffects(MixedProblem.typed(step.gives))
                let next = reference.applying(effects)
                let libraryNext = library.applying(compiled)
                XCTAssertEqual(
                    exact(MixedProblem.named(libraryNext.values)), exact(next.values), "applying \(index) \(step.name)"
                )
                ask(libraryNext, next, "\(index) after \(step.name)")
                // The state reached pins every fact the effects touched.
                XCTAssertEqual(
                    exact(MixedProblem.named(libraryNext.conditions(pinning: compiled).conditions)),
                    exact(next.conditions(pinning: effects)),
                    "pinning \(index) \(step.name)"
                )
                XCTAssertTrue(libraryNext.satisfies(libraryNext.conditions(pinning: compiled)))
                // A state reached by effects is the state built from its facts.
                let rebuilt = RichWorldState(libraryNext.values)
                XCTAssertEqual(libraryNext, rebuilt, "rebuilt \(index) \(step.name)")
                XCTAssertEqual(libraryNext.hashValue, rebuilt.hashValue, "hash of rebuilt \(index) \(step.name)")
            }
        }

        XCTAssertGreaterThan(satisfied, 2_000)
        XCTAssertGreaterThan(unsatisfied, 2_000)
        XCTAssertGreaterThan(unknownNumbers, 300)
    }

    // MARK: - Equality and hashing

    func testStatesAreEqualAndHashAlikeExactlyWhenTheReferenceSaysSo() {
        var generator = PropertyBasedTests.SplitMix64(state: 0xE9_0A11)
        var equalPairs = 0
        var reachedTwoWays = 0

        for index in 0..<400 {
            let problem = MixedProblem.random(&generator)
            // States near the start, reached by different routes: a step
            // once, the same step twice, two steps in either order. Some of
            // them are the same state, most are not.
            var reference = [ReferenceRichWorldState(MixedProblem.keyed(problem.start))]
            var library = [RichWorldState(MixedProblem.typed(problem.start))]
            let steps = problem.steps.prefix(5).map { MixedProblem.keyed($0.gives) }
            let compiled = problem.steps.prefix(5).map { RichEffects(MixedProblem.typed($0.gives)) }
            for step in steps.indices {
                reference.append(reference[0].applying(steps[step]))
                library.append(library[0].applying(compiled[step]))
                reference.append(reference[reference.count - 1].applying(steps[step]))
                library.append(library[library.count - 1].applying(compiled[step]))
            }
            for first in steps.indices {
                for second in steps.indices where second != first {
                    reference.append(reference[0].applying(steps[first]).applying(steps[second]))
                    library.append(library[0].applying(compiled[first]).applying(compiled[second]))
                }
            }

            for first in reference.indices {
                // However a state was reached, it is the state built from
                // its facts, and hashes as that one does.
                let rebuilt = RichWorldState(library[first].values)
                XCTAssertEqual(library[first], rebuilt, "problem \(index): \(first) rebuilt")
                XCTAssertEqual(library[first].hashValue, rebuilt.hashValue, "problem \(index): hash of \(first) rebuilt")

                for second in reference.indices {
                    let same = reference[first] == reference[second]
                    XCTAssertEqual(library[first] == library[second], same, "problem \(index): \(first) and \(second)")
                    guard same else { continue }
                    XCTAssertEqual(library[first].hashValue, library[second].hashValue, "problem \(index)")
                    if first < second {
                        equalPairs += 1
                        if first > 2 * steps.count { reachedTwoWays += 1 }
                    }
                }
            }
            XCTAssertEqual(Set(library).count, Set(reference).count, "problem \(index)")
        }

        XCTAssertGreaterThan(equalPairs, 1_000)
        // Two different steps taken in one order and in the other, ending
        // in the same state.
        XCTAssertGreaterThan(reachedTwoWays, 200)
    }

    // MARK: - Numbers at the edges

    /// The numbers a random draw of small values never reaches: the ends of
    /// `Int`, integers a `Double` cannot hold, infinities, a negative zero,
    /// thresholds between two integers on either side of zero — and no
    /// number at all. NaN is left out on purpose — what a state holding one
    /// is equal to is the one thing the rebuilt state is meant to answer
    /// differently.
    func testNumbersAtTheEdgesAgree() {
        let values: [StateValue] = [
            .integer(0), .integer(7), .integer(-7), .integer(.max), .integer(.min), .integer(.max - 1),
            .integer(1 << 53), .integer((1 << 53) + 1), .integer(-(1 << 53) - 1),
            .real(0), .real(-0.0), .real(0.5), .real(-0.5), .real(7), .real(-7.5), .real(1e20), .real(-1e20),
            .real(Double(1 << 53)), .real(.infinity), .real(-.infinity), .real(.greatestFiniteMagnitude),
        ]
        let deltas: [Double] = [0, -0.0, 1, -1, 0.5, -0.5, 2, 1e20, -1e20, .infinity, -.infinity, Double(Int.max)]
        let sets: [StateEffect] = values.map { .set($0) }
        let effects = sets + deltas.map { .add($0) } + deltas.map { .subtract($0) }
        var conditions: [StateCondition] = values.map { .equals($0) } + values.map { .notEquals($0) }
        let thresholds: [Double] = [
            0, -0.0, 0.5, -0.5, -1.5, 7, -7, -7.5, 1e20, .infinity, -.infinity,
            Double(1 << 53), Double(Int.max),
        ]
        for threshold in thresholds {
            conditions += [
                .greaterThan(threshold), .greaterThanOrEqual(threshold),
                .lessThan(threshold), .lessThanOrEqual(threshold),
            ]
        }

        // Fact 10 of the schema is a number.
        let n = MixedFact(rawValue: 10)
        XCTAssertEqual(n.kind, .number)

        func ask(_ library: RichWorldState<MixedFact>, _ reference: ReferenceRichWorldState, _ what: String) {
            for condition in conditions {
                XCTAssertEqual(
                    library.satisfies([n: condition]), reference.satisfies(["n": condition]),
                    "\(what) against \(condition)"
                )
                XCTAssertEqual(
                    library.heuristicDistance(to: [n: condition]), reference.heuristicDistance(to: ["n": condition]),
                    "distance of \(what) to \(condition)"
                )
            }
        }
        func state(_ value: StateValue?) -> RichWorldState<MixedFact> {
            value.map { [n: $0] } ?? RichWorldState()
        }

        var checked = 0
        var notANumber = 0
        // `nil`: the fact is unknown. It can be asked about and set, and
        // not added to.
        for value in [nil] + values.map(Optional.some) {
            let facts: [String: StateValue] = value.map { ["n": $0] } ?? [:]
            let reference = ReferenceRichWorldState(facts)
            let library = state(value)
            let name = value.map { "\($0)" } ?? "an unknown fact"
            ask(library, reference, name)

            for effect in value == nil ? sets : effects {
                let expected = reference.applying(["n": effect])
                let found = library.applying([n: effect])
                // Opposite infinities add up to NaN, which equals nothing,
                // itself included: all that can be asked is that both got one.
                if case .real(let sum)? = expected.values["n"], sum.isNaN {
                    guard case .real(let other)? = found[n], other.isNaN else {
                        XCTFail("\(effect) applied to \(name): expected NaN, got \(found.values)")
                        continue
                    }
                    notANumber += 1
                    continue
                }
                XCTAssertEqual(
                    exact(found.values.map { ["n": $0.value] }.first ?? [:]), exact(expected.values),
                    "\(effect) applied to \(name)"
                )
                ask(found, expected, "\(effect) applied to \(name)")
                XCTAssertEqual(
                    exact(found.conditions(pinning: [n: effect]).conditions.map { ["n": $0.value] }.first ?? [:]),
                    exact(expected.conditions(pinning: ["n": effect])),
                    "pinning \(effect) on \(name)"
                )
                // What comes out is equal, and hashes alike, exactly where
                // the reference says so — an integer and the same real do not.
                for other in values {
                    let same = expected == ReferenceRichWorldState(["n": other])
                    XCTAssertEqual(found == state(other), same, "\(effect) on \(name) against \(other)")
                    if same {
                        XCTAssertEqual(found.hashValue, state(other).hashValue)
                    }
                }
                checked += 1
            }
        }
        XCTAssertEqual(notANumber, 4)
        XCTAssertEqual(checked + notANumber, values.count * effects.count + sets.count)
    }

    // MARK: - Text

    /// Text is compared as `String` compares it and by nothing less: not by
    /// length, not by a prefix, not byte for byte — two spellings of one
    /// letter are the same text.
    func testTextIsComparedAsStringsAre() {
        let words = MixedProblem.words
        XCTAssertEqual("\u{E9}", "e\u{301}", "the two spellings are one string")
        XCTAssertNotEqual(Array("\u{E9}".utf8), Array("e\u{301}".utf8))

        // Fact 17 of the schema is text.
        let t = MixedFact(rawValue: 17)
        XCTAssertEqual(t.kind, .text)

        var equalPairs = 0
        for word in words {
            let reference = ReferenceRichWorldState(["t": .text(word)])
            let library: RichWorldState<MixedFact> = [t: .text(word)]
            for other in words {
                for condition in [StateCondition.equals(.text(other)), .notEquals(.text(other))] {
                    XCTAssertEqual(
                        library.satisfies([t: condition]), reference.satisfies(["t": condition]),
                        "'\(word)' against \(condition)"
                    )
                    XCTAssertEqual(
                        library.heuristicDistance(to: [t: condition]), reference.heuristicDistance(to: ["t": condition])
                    )
                }

                // Set from another word, and from nothing.
                for start in [library, RichWorldState()] {
                    let set = start.applying([t: .set(.text(other))])
                    let expected = ReferenceRichWorldState(["t": .text(other)])
                    XCTAssertEqual(exact(["t": set[t]!]), exact(expected.values))
                    XCTAssertEqual(
                        exact(["t": set.conditions(pinning: [t: .set(.text(other))]).conditions[t]!]),
                        exact(expected.conditions(pinning: ["t": .set(.text(other))]))
                    )
                    let same = expected == reference
                    XCTAssertEqual(set == library, same, "'\(other)' set over '\(word)'")
                    if same {
                        XCTAssertEqual(set.hashValue, library.hashValue, "'\(other)' and '\(word)' hash apart")
                        equalPairs += 1
                    }
                }
            }
        }
        // Every word with itself, and the two spellings with each other,
        // from either start.
        XCTAssertEqual(equalPairs, 2 * (words.count + 2))
    }
}
