import XCTest
@testable import SwiftGOAP

/// Choosing between goals by utility: `priority - plan.totalCost`. Any `Int`
/// is a valid priority, the goal chosen does not depend on the order the
/// goals are listed in beyond settling ties, and goals are planned from the
/// highest priority down so that as many as possible are skipped.
final class GoalSelectionTests: XCTestCase {
    typealias Prim = BasicAction<BooleanWorldState>

    // MARK: - Fixtures

    private final class Counter: @unchecked Sendable {
        var value = 0
    }

    /// A fixed-cost action that counts how often the planner asks its cost.
    private struct Counted: GOAPAction {
        typealias State = BooleanWorldState
        let name: String
        let cost: Int
        let preconditions: BooleanWorldState
        let effects: BooleanWorldState
        let counter: Counter
        var minimumCost: Int { cost }

        func cost(in state: BooleanWorldState) -> Int {
            counter.value += 1
            return cost
        }
    }

    private func achieve(_ fact: Int, cost: Int = 1) -> Prim {
        Prim(
            name: "achieve\(fact)", cost: cost,
            preconditions: BooleanWorldState.facts([(fact, false)]),
            effects: BooleanWorldState.facts([(fact, true)])
        )
    }

    private func goal(_ name: String, fact: Int, priority: Int) -> GOAPGoal<BooleanWorldState> {
        GOAPGoal(name: name, conditions: BooleanWorldState.facts([(fact, true)]), priority: priority)
    }

    private func nothingDone(_ facts: Int = 8) -> BooleanWorldState {
        BooleanWorldState.facts((0..<facts).map { ($0, false) })
    }

    private let planner = GOAPPlanner<BooleanWorldState>()

    // MARK: - The score itself

    func testUtilityIsPriorityLessCost() {
        XCTAssertEqual(goal("g", fact: 0, priority: 10).utility(afterPaying: 4), 6)
        XCTAssertEqual(goal("g", fact: 0, priority: 2).utility(afterPaying: 5), -3)
        XCTAssertEqual(goal("g", fact: 0, priority: -7).utility(afterPaying: 0), -7)
    }

    func testUtilityStopsAtTheEndsOfInt() {
        XCTAssertEqual(goal("g", fact: 0, priority: .min).utility(afterPaying: 0), .min)
        XCTAssertEqual(goal("g", fact: 0, priority: .min).utility(afterPaying: 1), .min)
        XCTAssertEqual(goal("g", fact: 0, priority: .min + 3).utility(afterPaying: 3), .min)
        XCTAssertEqual(goal("g", fact: 0, priority: .min + 3).utility(afterPaying: .max), .min)
        XCTAssertEqual(goal("g", fact: 0, priority: .max).utility(afterPaying: 0), .max)
        XCTAssertEqual(goal("g", fact: 0, priority: .max).utility(afterPaying: 1), .max - 1)
        XCTAssertEqual(goal("g", fact: 0, priority: 0).utility(afterPaying: .max), -.max)
    }

    // MARK: - Priorities at the ends of Int

    func testGoalOfLastResortIsPlanned() {
        // Int.min is a natural priority for "only when nothing else": the
        // score used to leave Int's range as soon as the plan cost anything.
        let chosen = planner.plan(
            from: nothingDone(),
            goals: [goal("idle", fact: 0, priority: .min)],
            actions: [achieve(0)],
            selectingBy: .maxUtility
        )
        XCTAssertEqual(chosen?.goal.name, "idle")
        XCTAssertEqual(chosen?.plan.actions.map(\.name), ["achieve0"])
    }

    func testGoalOfLastResortLosesToAnOrdinaryGoalInEitherOrder() {
        let idle = goal("idle", fact: 0, priority: .min)
        let work = goal("work", fact: 1, priority: 5)
        let actions = [achieve(0), achieve(1)]

        for goals in [[idle, work], [work, idle]] {
            let chosen = planner.plan(from: nothingDone(), goals: goals, actions: actions, selectingBy: .maxUtility)
            XCTAssertEqual(chosen?.goal.name, "work")
        }
    }

    func testGoalOfLastResortIsTakenWhenTheOthersHaveNoPlan() {
        let idle = goal("idle", fact: 0, priority: .min)
        let impossible = goal("impossible", fact: 5, priority: 9)
        for goals in [[idle, impossible], [impossible, idle]] {
            let chosen = planner.plan(from: nothingDone(), goals: goals, actions: [achieve(0)], selectingBy: .maxUtility)
            XCTAssertEqual(chosen?.goal.name, "idle")
        }
    }

    func testSatisfiedGoalWithTheLowestPriorityIsStillChosen() {
        // It scores exactly Int.min, which used to count as "no goal yet".
        let start = BooleanWorldState.facts([(0, true)])
        let idle = goal("idle", fact: 0, priority: .min)

        let chosen = planner.plan(from: start, goals: [idle], actions: [achieve(0)], selectingBy: .maxUtility)
        XCTAssertEqual(chosen?.goal.name, "idle")
        XCTAssertEqual(chosen?.plan.isEmpty, true)

        let byPriority = planner.plan(from: start, goals: [idle], actions: [achieve(0)], selectingBy: .priority)
        XCTAssertEqual(byPriority?.goal.name, "idle")
    }

    func testHighestPossiblePriorityIsPlanned() {
        let chosen = planner.plan(
            from: nothingDone(),
            goals: [goal("ordinary", fact: 0, priority: 5), goal("urgent", fact: 1, priority: .max)],
            actions: [achieve(0), achieve(1, cost: 40)],
            selectingBy: .maxUtility
        )
        XCTAssertEqual(chosen?.goal.name, "urgent")
    }

    func testGoalsBelowTheRangeOfIntTieAndTheFirstListedWins() {
        // Both would score below Int.min; both are held there.
        let a = goal("a", fact: 0, priority: .min)
        let b = goal("b", fact: 1, priority: .min + 1)
        let actions = [achieve(0, cost: 2), achieve(1, cost: 2)]

        XCTAssertEqual(
            planner.plan(from: nothingDone(), goals: [a, b], actions: actions, selectingBy: .maxUtility)?.goal.name, "a"
        )
        XCTAssertEqual(
            planner.plan(from: nothingDone(), goals: [b, a], actions: actions, selectingBy: .maxUtility)?.goal.name, "b"
        )
    }

    // MARK: - Ties

    func testTieGoesToTheGoalListedFirstWhateverThePriorities() {
        // "small" scores 5 - 3 = 2 and "big" scores 10 - 8 = 2. Planning from
        // the highest priority down must not hand the tie to "big".
        let small = goal("small", fact: 0, priority: 5)
        let big = goal("big", fact: 1, priority: 10)
        let actions = [achieve(0, cost: 3), achieve(1, cost: 8)]

        XCTAssertEqual(
            planner.plan(from: nothingDone(), goals: [small, big], actions: actions, selectingBy: .maxUtility)?.goal.name,
            "small"
        )
        XCTAssertEqual(
            planner.plan(from: nothingDone(), goals: [big, small], actions: actions, selectingBy: .maxUtility)?.goal.name,
            "big"
        )
    }

    func testTieAmongThreeGoesToTheFirstListed() {
        let goals = [
            goal("p6", fact: 0, priority: 6), goal("p9", fact: 1, priority: 9), goal("p7", fact: 2, priority: 7),
        ]
        // Every goal scores 4.
        let actions = [achieve(0, cost: 2), achieve(1, cost: 5), achieve(2, cost: 3)]

        for order in [[0, 1, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
            let listed = order.map { goals[$0] }
            let chosen = planner.plan(from: nothingDone(), goals: listed, actions: actions, selectingBy: .maxUtility)
            XCTAssertEqual(chosen?.goal.name, listed[0].name, "order \(order)")
        }
    }

    // MARK: - How many goals are searched

    /// Eight goals one action away each, with priorities 10, 20 … 80.
    private func ladder(_ counter: Counter) -> (goals: [GOAPGoal<BooleanWorldState>], actions: [Counted]) {
        let goals = (0..<8).map { goal("g\($0)", fact: $0, priority: ($0 + 1) * 10) }
        let actions = (0..<8).map {
            Counted(
                name: "a\($0)", cost: 2,
                preconditions: BooleanWorldState.facts([($0, false)]),
                effects: BooleanWorldState.facts([($0, true)]),
                counter: counter
            )
        }
        return (goals, actions)
    }

    func testListingOrderDoesNotChangeTheWorkDone() {
        // The top goal scores 78 and no other can pass 68, so one search is
        // enough — whichever end of the list the top goal is at.
        let alone = Counter()
        let single = ladder(alone)
        _ = planner.plan(from: nothingDone(), goals: [single.goals[7]], actions: single.actions, selectingBy: .maxUtility)

        var work: [Int] = []
        for arrange in [{ $0 }, { Array($0.reversed()) }] as [([GOAPGoal<BooleanWorldState>]) -> [GOAPGoal<BooleanWorldState>]] {
            let counter = Counter()
            let all = ladder(counter)
            let chosen = planner.plan(
                from: nothingDone(), goals: arrange(all.goals), actions: all.actions, selectingBy: .maxUtility
            )
            XCTAssertEqual(chosen?.goal.name, "g7")
            work.append(counter.value)
        }

        XCTAssertEqual(work[0], work[1])
        XCTAssertEqual(work[0], alone.value, "only the top goal should have been searched")
    }

    // MARK: - Against planning every goal

    func testMaxUtilityMatchesPlanningEveryGoalAtAnyPriorityAndInAnyOrder() {
        var rng = PropertyBasedTests.SplitMix64(state: 0x60A1_5E1E_C7ED)
        let numFacts = 6
        let planner = GOAPPlanner<BooleanWorldState>(maxNodes: 5_000)
        // Ordinary values, close together so that ties are common, and the
        // ends of Int with their neighbours.
        let priorities = [Int.min, .min + 1, .min + 2, -2, 0, 1, 2, 3, 3, 4, 5, .max - 1, .max]
        var chosen = 0

        for iteration in 0..<400 {
            let cheapest = iteration % 3 == 0 ? 0 : 1
            var actions: [Prim] = []
            for i in 0..<Int.random(in: 2...6, using: &rng) {
                var pre: [(Int, Bool)] = []
                var eff: [(Int, Bool)] = []
                for fact in 0..<numFacts {
                    if Int.random(in: 0..<4, using: &rng) == 0 { pre.append((fact, Bool.random(using: &rng))) }
                    if Int.random(in: 0..<4, using: &rng) == 0 { eff.append((fact, Bool.random(using: &rng))) }
                }
                actions.append(Prim(
                    name: "a\(i)",
                    cost: Int.random(in: cheapest...4, using: &rng),
                    preconditions: BooleanWorldState.facts(pre),
                    effects: BooleanWorldState.facts(eff)
                ))
            }
            let start = BooleanWorldState.facts((0..<numFacts).map { ($0, Bool.random(using: &rng)) })
            var goals: [GOAPGoal<BooleanWorldState>] = []
            for g in 0..<Int.random(in: 1...6, using: &rng) {
                var facts: [(Int, Bool)] = []
                for fact in 0..<numFacts where Int.random(in: 0..<4, using: &rng) == 0 {
                    facts.append((fact, Bool.random(using: &rng)))
                }
                goals.append(GOAPGoal(
                    name: "g\(g)",
                    conditions: BooleanWorldState.facts(facts),
                    priority: priorities.randomElement(using: &rng)!
                ))
            }

            // Each problem is asked twice: as generated and shuffled.
            for listed in [goals, goals.shuffled(using: &rng)] {
                // Plan every goal; the first listed among the best scores wins.
                var expected: (goal: GOAPGoal<BooleanWorldState>, plan: GOAPPlan<Prim>)?
                var bestScore = Int.min
                for goal in listed {
                    guard let plan = planner.plan(from: start, goal: goal.conditions, actions: actions) else { continue }
                    let (difference, overflowed) = goal.priority.subtractingReportingOverflow(plan.totalCost)
                    let score = overflowed ? Int.min : difference
                    if expected == nil || score > bestScore {
                        bestScore = score
                        expected = (goal, plan)
                    }
                }

                let actual = planner.plan(from: start, goals: listed, actions: actions, selectingBy: .maxUtility)
                let context = "iteration \(iteration), goals \(listed.map(\.name))"
                XCTAssertEqual(actual?.goal.name, expected?.goal.name, context)
                XCTAssertEqual(actual?.plan.actions.map(\.name), expected?.plan.actions.map(\.name), context)
                if actual != nil { chosen += 1 }
            }
        }

        XCTAssertGreaterThan(chosen, 300)
    }

    // MARK: - Hierarchies choose the same way

    func testHierarchyPlansAGoalOfLastResort() throws {
        let tasks: [GOAPTask<Prim>] = [.primitive(achieve(0)), .primitive(achieve(1))]

        let alone = try planner.planHierarchically(
            from: nothingDone(), goals: [goal("idle", fact: 0, priority: .min)], tasks: tasks, selectingBy: .maxUtility
        ).get()
        XCTAssertEqual(alone.goal.name, "idle")

        let withWork = try planner.planHierarchically(
            from: nothingDone(),
            goals: [goal("idle", fact: 0, priority: .min), goal("work", fact: 1, priority: 5)],
            tasks: tasks,
            selectingBy: .maxUtility
        ).get()
        XCTAssertEqual(withWork.goal.name, "work")
    }

    func testHierarchyChoosesASatisfiedGoalWithTheLowestPriority() throws {
        let chosen = try planner.planHierarchically(
            from: BooleanWorldState.facts([(0, true)]),
            goals: [goal("idle", fact: 0, priority: .min)],
            tasks: [GOAPTask<Prim>.primitive(achieve(0))],
            selectingBy: .maxUtility
        ).get()
        XCTAssertEqual(chosen.goal.name, "idle")
        XCTAssertEqual(chosen.plan.flattened.isEmpty, true)
    }
}
