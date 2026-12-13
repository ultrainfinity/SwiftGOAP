import XCTest
@testable import SwiftGOAP

/// `GOAPPlanner.search` runs the same search as `plan` and reports what it
/// found out: why there is no plan, how much work it took, how near the goal
/// the actions get, and which actions never came into play.
final class SearchDiagnosticsTests: XCTestCase {
    typealias Action = BasicAction<BooleanWorldState>

    // MARK: - Fixtures

    // Facts: 0=hasGun, 1=gunLoaded, 2=enemyDead
    private let pickup = Action(
        name: "pickupGun",
        preconditions: BooleanWorldState.facts([(0, false)]),
        effects: BooleanWorldState.facts([(0, true)])
    )
    private let load = Action(
        name: "loadGun",
        preconditions: BooleanWorldState.facts([(0, true), (1, false)]),
        effects: BooleanWorldState.facts([(1, true)])
    )
    private let shoot = Action(
        name: "shootEnemy",
        preconditions: BooleanWorldState.facts([(0, true), (1, true)]),
        effects: BooleanWorldState.facts([(1, false), (2, true)])
    )
    private let unarmed = BooleanWorldState.facts([(0, false), (1, false), (2, false)])
    private let enemyDead = BooleanWorldState.facts([(2, true)])

    /// `length` facts, all false; action `i` sets fact `i` and needs fact
    /// `i - 1`. The goal is every fact true, so the only plan is the chain.
    private func chain(length: Int) -> (start: BooleanWorldState, goal: BooleanWorldState, actions: [Action]) {
        let start = BooleanWorldState.facts((0..<length).map { ($0, false) })
        let goal = BooleanWorldState.facts((0..<length).map { ($0, true) })
        let actions = (0..<length).map { i in
            Action(
                name: "step\(i)",
                preconditions: BooleanWorldState.facts(i == 0 ? [(0, false)] : [(i - 1, true), (i, false)]),
                effects: BooleanWorldState.facts([(i, true)])
            )
        }
        return (start, goal, actions)
    }

    // MARK: - A search that succeeds

    func testReportOfSuccessfulSearchCarriesThePlan() {
        let planner = GOAPPlanner<BooleanWorldState>()
        let actions = [pickup, load, shoot]

        let report = planner.search(from: unarmed, goal: enemyDead, actions: actions)
        let plan = planner.plan(from: unarmed, goal: enemyDead, actions: actions)

        XCTAssertNil(report.failure)
        XCTAssertEqual(report.plan?.actions.map(\.name), ["pickupGun", "loadGun", "shootEnemy"])
        XCTAssertEqual(report.plan?.actions.map(\.name), plan?.actions.map(\.name))
        XCTAssertEqual(report.plan?.states, plan?.states)
    }

    func testClosestIsThePlanWhenTheSearchSucceeds() {
        let report = GOAPPlanner<BooleanWorldState>()
            .search(from: unarmed, goal: enemyDead, actions: [pickup, load, shoot])

        XCTAssertEqual(report.closest.actions.map(\.name), report.plan?.actions.map(\.name))
        XCTAssertEqual(report.closest.states, report.plan?.states)
        XCTAssertEqual(report.remainingDistance, 0)
    }

    func testStatisticsOfALinearSearch() {
        let report = GOAPPlanner<BooleanWorldState>()
            .search(from: unarmed, goal: enemyDead, actions: [pickup, load, shoot])

        // Three states are expanded (start, armed, loaded); each has exactly
        // one applicable action, so the frontier never holds more than one.
        XCTAssertEqual(report.statistics, GOAPSearchStatistics(
            expandedNodes: 3, generatedNodes: 3, reachedStates: 4,
            reopenedNodes: 0, peakFrontier: 1
        ))
        XCTAssertEqual(report.inapplicableActions, [])
    }

    func testGoalAlreadySatisfiedTakesNoWork() {
        let done = BooleanWorldState.facts([(0, true), (1, false), (2, true)])
        let report = GOAPPlanner<BooleanWorldState>()
            .search(from: done, goal: enemyDead, actions: [pickup, load, shoot])

        XCTAssertEqual(report.plan?.isEmpty, true)
        XCTAssertEqual(report.closest.states, [done])
        XCTAssertEqual(report.remainingDistance, 0)
        XCTAssertEqual(report.statistics, GOAPSearchStatistics(
            expandedNodes: 0, generatedNodes: 0, reachedStates: 1,
            reopenedNodes: 0, peakFrontier: 0
        ))
        XCTAssertEqual(report.inapplicableActions, [])
    }

    // MARK: - Unreachable goals

    func testUnreachableGoalIsReportedAsSuch() {
        // Nothing kills the enemy.
        let report = GOAPPlanner<BooleanWorldState>()
            .search(from: unarmed, goal: enemyDead, actions: [pickup, load])

        XCTAssertNil(report.plan)
        XCTAssertEqual(report.failure, .unreachable)
        // Every reachable state — unarmed, armed, loaded — was expanded.
        XCTAssertEqual(report.statistics.expandedNodes, 3)
        XCTAssertEqual(report.statistics.reachedStates, 3)
    }

    func testClosestShowsHowFarTheActionsGet() {
        // Facts: 0=hasGun, 1=gunLoaded, 3=hasKey. Nothing provides the key.
        let start = BooleanWorldState.facts([(0, false), (1, false), (3, false)])
        let goal = BooleanWorldState.facts([(0, true), (1, true), (3, true)])

        let report = GOAPPlanner<BooleanWorldState>()
            .search(from: start, goal: goal, actions: [pickup, load])

        XCTAssertEqual(report.failure, .unreachable)
        XCTAssertEqual(report.closest.actions.map(\.name), ["pickupGun", "loadGun"])
        XCTAssertEqual(report.remainingDistance, 1)
        XCTAssertEqual(
            report.closest.states.last,
            BooleanWorldState.facts([(0, true), (1, true), (3, false)])
        )
    }

    func testClosestIsEmptyWhenNoActionHelps() {
        // Picking up and loading the gun leave the one goal fact as unmet as
        // it was at the start.
        let report = GOAPPlanner<BooleanWorldState>()
            .search(from: unarmed, goal: enemyDead, actions: [pickup, load])

        XCTAssertTrue(report.closest.isEmpty)
        XCTAssertEqual(report.closest.states, [unarmed])
        XCTAssertEqual(report.remainingDistance, 1)
    }

    func testClosestPrefersTheCheaperOfEquallyNearStates() {
        // Facts: 0=a, 1=b (never provided), 2=marker.
        let dear = Action(
            name: "dearA", cost: 5,
            preconditions: BooleanWorldState.facts([(0, false)]),
            effects: BooleanWorldState.facts([(0, true), (2, true)])
        )
        let cheap = Action(
            name: "cheapA", cost: 1,
            preconditions: BooleanWorldState.facts([(0, false)]),
            effects: BooleanWorldState.facts([(0, true)])
        )
        let start = BooleanWorldState.facts([(0, false), (1, false), (2, false)])
        let goal = BooleanWorldState.facts([(0, true), (1, true)])

        // The dear route is offered first; the cheap one still wins the tie.
        let report = GOAPPlanner<BooleanWorldState>()
            .search(from: start, goal: goal, actions: [dear, cheap])

        XCTAssertEqual(report.failure, .unreachable)
        XCTAssertEqual(report.closest.actions.map(\.name), ["cheapA"])
        XCTAssertEqual(report.closest.totalCost, 1)
        XCTAssertEqual(report.remainingDistance, 1)
    }

    // MARK: - Actions that never apply

    func testActionsThatNeverApplyAreListedInTheOrderMet() {
        // Facts: 3=hasKey, 4=doorOpen, 5=guardBribed. Nothing sets 3 or 5.
        let openDoor = Action(
            name: "openDoor",
            preconditions: BooleanWorldState.facts([(3, true)]),
            effects: BooleanWorldState.facts([(4, true)])
        )
        let bribeGuard = Action(
            name: "bribeGuard",
            preconditions: BooleanWorldState.facts([(5, true)]),
            effects: BooleanWorldState.facts([(4, true)])
        )
        let start = BooleanWorldState.facts((0...5).map { ($0, false) })
        let goal = BooleanWorldState.facts([(4, true)])

        let report = GOAPPlanner<BooleanWorldState>()
            .search(from: start, goal: goal, actions: [openDoor, pickup, load, bribeGuard])

        XCTAssertEqual(report.failure, .unreachable)
        XCTAssertEqual(report.inapplicableActions, ["openDoor", "bribeGuard"])
    }

    func testActionThatAppliesOnceIsNotListed() {
        // `shoot` applies in exactly one of the three expanded states.
        let report = GOAPPlanner<BooleanWorldState>()
            .search(from: unarmed, goal: enemyDead, actions: [shoot, load, pickup])

        XCTAssertEqual(report.inapplicableActions, [])
    }

    func testPlanDoesNotNeedTheActionBookkeeping() {
        // `plan` and `search` walk the same states in the same order whether
        // or not actions are being told apart.
        let (start, goal, actions) = chain(length: 6)
        let planner = GOAPPlanner<BooleanWorldState>()

        XCTAssertEqual(
            planner.plan(from: start, goal: goal, actions: actions)?.actions.map(\.name),
            planner.search(from: start, goal: goal, actions: actions).plan?.actions.map(\.name)
        )
    }

    // MARK: - The node limit

    func testNodeLimitIsToldApartFromUnreachable() {
        let (start, goal, actions) = chain(length: 6)

        let tight = GOAPPlanner<BooleanWorldState>(maxNodes: 3)
            .search(from: start, goal: goal, actions: actions)
        XCTAssertNil(tight.plan)
        XCTAssertEqual(tight.failure, .nodeLimitReached)

        let roomy = GOAPPlanner<BooleanWorldState>(maxNodes: 10)
            .search(from: start, goal: goal, actions: actions)
        XCTAssertNil(roomy.failure)
        XCTAssertEqual(roomy.plan?.count, 6)
    }

    func testNodeLimitReportsProgressSoFar() {
        let (start, goal, actions) = chain(length: 6)

        let report = GOAPPlanner<BooleanWorldState>(maxNodes: 3)
            .search(from: start, goal: goal, actions: actions)

        // Three expansions generate the first three links of the chain.
        XCTAssertEqual(report.statistics.expandedNodes, 3)
        XCTAssertEqual(report.statistics.generatedNodes, 3)
        XCTAssertEqual(report.statistics.reachedStates, 4)
        XCTAssertEqual(report.closest.actions.map(\.name), ["step0", "step1", "step2"])
        XCTAssertEqual(report.remainingDistance, 3)
    }

    func testExpandedNodesNeverExceedTheLimit() {
        let (start, goal, actions) = chain(length: 8)
        for limit in 0...9 {
            let report = GOAPPlanner<BooleanWorldState>(maxNodes: limit)
                .search(from: start, goal: goal, actions: actions)
            XCTAssertLessThanOrEqual(report.statistics.expandedNodes, limit)
            XCTAssertEqual(report.failure, limit < 8 ? .nodeLimitReached : nil, "limit \(limit)")
        }
    }

    func testZeroNodeLimitExpandsNothing() {
        let report = GOAPPlanner<BooleanWorldState>(maxNodes: 0)
            .search(from: unarmed, goal: enemyDead, actions: [pickup, load, shoot])

        XCTAssertEqual(report.failure, .nodeLimitReached)
        XCTAssertEqual(report.statistics, GOAPSearchStatistics(
            expandedNodes: 0, generatedNodes: 0, reachedStates: 1,
            reopenedNodes: 0, peakFrontier: 1
        ))
        XCTAssertTrue(report.closest.isEmpty)
        XCTAssertEqual(report.remainingDistance, 1)
        // No state was expanded, so no action was ever offered.
        XCTAssertEqual(report.inapplicableActions, [])
    }

    // MARK: - Reopened states

    func testReopenedStatesAreCounted() {
        // Facts: 0=x, 1=y, 2=c, 3=d, 4=e, 5=f. The goal needs c, d, e and f.
        // Going straight to X looks best (three goal facts at once) and X is
        // expanded first; the detour through Y then reaches X more cheaply,
        // so X is reopened and the final plan takes the detour.
        let direct = Action(
            name: "direct", cost: 5,
            preconditions: BooleanWorldState.facts([(0, false), (1, false)]),
            effects: BooleanWorldState.facts([(0, true), (3, true), (4, true), (5, true)])
        )
        let toY = Action(
            name: "toY", cost: 3,
            preconditions: BooleanWorldState.facts([(0, false), (1, false)]),
            effects: BooleanWorldState.facts([(1, true)])
        )
        let yToX = Action(
            name: "yToX", cost: 1,
            preconditions: BooleanWorldState.facts([(1, true)]),
            effects: BooleanWorldState.facts([(0, true), (1, false), (3, true), (4, true), (5, true)])
        )
        let finish = Action(
            name: "finish", cost: 5,
            preconditions: BooleanWorldState.facts([(0, true)]),
            effects: BooleanWorldState.facts([(2, true)])
        )
        let start = BooleanWorldState.facts((0...5).map { ($0, false) })
        let goal = BooleanWorldState.facts([(2, true), (3, true), (4, true), (5, true)])

        let report = GOAPPlanner<BooleanWorldState>()
            .search(from: start, goal: goal, actions: [direct, toY, yToX, finish])

        XCTAssertEqual(report.plan?.actions.map(\.name), ["toY", "yToX", "finish"])
        XCTAssertEqual(report.plan?.totalCost, 9)
        // Start, X, Y, then X again.
        XCTAssertEqual(report.statistics, GOAPSearchStatistics(
            expandedNodes: 4, generatedNodes: 5, reachedStates: 4,
            reopenedNodes: 1, peakFrontier: 2
        ))
    }

    // MARK: - Other entry points

    func testDynamicActionSourceGivesTheSameReport() {
        let actions = [pickup, load, shoot]
        let planner = GOAPPlanner<BooleanWorldState>()

        let fixed = planner.search(from: unarmed, goal: enemyDead, actions: actions)
        let dynamic = planner.search(from: unarmed, goal: enemyDead, actionsFor: { _ in actions })

        XCTAssertEqual(dynamic.plan?.actions.map(\.name), fixed.plan?.actions.map(\.name))
        XCTAssertEqual(dynamic.statistics, fixed.statistics)
        XCTAssertEqual(dynamic.inapplicableActions, fixed.inapplicableActions)
    }

    func testDynamicActionSourceOnlyCountsActionsItOffered() {
        // `shoot` is offered only once the gun is loaded, where it applies;
        // an action the closure never offers can't be listed.
        let report = GOAPPlanner<BooleanWorldState>().search(
            from: unarmed,
            goal: enemyDead,
            actionsFor: { state in
                state.get(1) == true ? [self.shoot] : [self.pickup, self.load]
            }
        )

        XCTAssertEqual(report.plan?.count, 3)
        XCTAssertEqual(report.inapplicableActions, [])
    }

    func testGoalOverloads() {
        let goal = GOAPGoal<BooleanWorldState>(name: "kill", conditions: enemyDead, priority: 1)
        let actions = [pickup, load, shoot]
        let planner = GOAPPlanner<BooleanWorldState>()

        XCTAssertEqual(planner.search(from: unarmed, goal: goal, actions: actions).plan?.count, 3)
        XCTAssertEqual(
            planner.search(from: unarmed, goal: goal, actionsFor: { _ in actions }).plan?.count,
            3
        )
    }

    func testRichStateReport() {
        let drink = BasicAction<ReferenceRichWorldState>(
            name: "drinkPotion",
            preconditions: ["potions": .greaterThan(0)],
            effects: ["health": .add(30), "potions": .subtract(1)]
        )
        let start = ReferenceRichWorldState(["health": 20, "potions": 2])
        let goal: [String: StateCondition] = ["health": .greaterThanOrEqual(100)]

        let report = GOAPPlanner<ReferenceRichWorldState>().search(from: start, goal: goal, actions: [drink])

        // 20 → 50 → 80, then the potions are gone.
        XCTAssertEqual(report.failure, .unreachable)
        XCTAssertEqual(report.statistics.expandedNodes, 3)
        XCTAssertEqual(report.statistics.reachedStates, 3)
        XCTAssertEqual(report.remainingDistance, 1)
        // The potion did apply while there were potions left.
        XCTAssertEqual(report.inapplicableActions, [])
    }

    // MARK: - Consistency with `plan`

    func testSearchAgreesWithPlanOnRandomProblems() {
        var rng = PropertyBasedTests.SplitMix64(state: 0x5EA2C4_D1A6_0057)
        let numFacts = 7
        var failures = 0

        for iteration in 0..<200 {
            var actions: [Action] = []
            for i in 0..<Int.random(in: 2...7, using: &rng) {
                var pre: [(Int, Bool)] = []
                var eff: [(Int, Bool)] = []
                for fact in 0..<numFacts {
                    if Int.random(in: 0..<4, using: &rng) == 0 { pre.append((fact, Bool.random(using: &rng))) }
                    if Int.random(in: 0..<4, using: &rng) == 0 { eff.append((fact, Bool.random(using: &rng))) }
                }
                actions.append(Action(
                    name: "a\(i)",
                    cost: Int.random(in: 1...4, using: &rng),
                    preconditions: BooleanWorldState.facts(pre),
                    effects: BooleanWorldState.facts(eff)
                ))
            }
            let start = BooleanWorldState.facts((0..<numFacts).map { ($0, Bool.random(using: &rng)) })
            var goalFacts: [(Int, Bool)] = []
            for fact in 0..<numFacts where Int.random(in: 0..<3, using: &rng) == 0 {
                goalFacts.append((fact, Bool.random(using: &rng)))
            }
            let goal = BooleanWorldState.facts(goalFacts)

            let planner = GOAPPlanner<BooleanWorldState>(maxNodes: 5_000)
            let plan = planner.plan(from: start, goal: goal, actions: actions)
            let report = planner.search(from: start, goal: goal, actions: actions)
            let context = "iteration \(iteration)"

            // Same answer as `plan`.
            XCTAssertEqual(report.plan?.actions.map(\.name), plan?.actions.map(\.name), context)
            XCTAssertEqual(report.plan == nil, report.failure != nil, context)

            // 2^7 states at most, so the limit is never what stops the search.
            if report.plan == nil {
                failures += 1
                XCTAssertEqual(report.failure, .unreachable, context)
            }

            // `closest` is a real route from the start, and `remainingDistance`
            // is measured at its end.
            var state = start
            XCTAssertEqual(report.closest.states.first, start, context)
            for (i, action) in report.closest.actions.enumerated() {
                XCTAssertTrue(state.satisfies(action.preconditions), context)
                state = state.applying(action.effects)
                XCTAssertEqual(report.closest.states[i + 1], state, context)
            }
            XCTAssertEqual(report.remainingDistance, state.heuristicDistance(to: goal), context)
            XCTAssertEqual(report.remainingDistance == 0, report.plan != nil, context)
            XCTAssertLessThanOrEqual(report.remainingDistance, start.heuristicDistance(to: goal), context)

            // Counters stay within what the search could have done.
            let stats = report.statistics
            XCTAssertLessThanOrEqual(stats.reachedStates, stats.generatedNodes + 1, context)
            XCTAssertLessThanOrEqual(stats.reachedStates, 1 << numFacts, context)
            XCTAssertLessThanOrEqual(stats.reopenedNodes, stats.generatedNodes, context)
            XCTAssertLessThanOrEqual(stats.peakFrontier, stats.generatedNodes + 1, context)

            // After an exhaustive search an action listed as never applicable
            // really has no reachable state it could run in; `closest` ends in
            // one such state.
            let names = Set(actions.map(\.name))
            XCTAssertTrue(names.isSuperset(of: report.inapplicableActions), context)
            if report.failure == .unreachable {
                for action in actions where report.inapplicableActions.contains(action.name) {
                    XCTAssertFalse(start.satisfies(action.preconditions), context)
                    XCTAssertFalse(state.satisfies(action.preconditions), context)
                }
            }
        }

        // The generator has to produce both outcomes for the checks to mean much.
        XCTAssertGreaterThan(failures, 10)
        XCTAssertLessThan(failures, 190)
    }

    func testReportIsDeterministic() {
        let (start, goal, actions) = chain(length: 6)
        let planner = GOAPPlanner<BooleanWorldState>(maxNodes: 4)

        let first = planner.search(from: start, goal: goal, actions: actions)
        let second = planner.search(from: start, goal: goal, actions: actions)

        XCTAssertEqual(first.failure, second.failure)
        XCTAssertEqual(first.statistics, second.statistics)
        XCTAssertEqual(first.closest.states, second.closest.states)
        XCTAssertEqual(first.inapplicableActions, second.inapplicableActions)
    }

    // MARK: - Descriptions

    func testDescriptionOfASuccessfulSearch() {
        let report = GOAPPlanner<BooleanWorldState>()
            .search(from: unarmed, goal: enemyDead, actions: [pickup, load, shoot])

        XCTAssertEqual(
            report.description,
            "plan of 3 (cost 3): pickupGun, loadGun, shootEnemy; "
                + "3 expanded, 3 generated, 4 states reached, 0 reopened, peak frontier 1"
        )
    }

    func testDescriptionOfAnAlreadySatisfiedGoal() {
        let done = BooleanWorldState.facts([(2, true)])
        let report = GOAPPlanner<BooleanWorldState>().search(from: done, goal: enemyDead, actions: [shoot])

        XCTAssertEqual(
            report.description,
            "goal already satisfied; 0 expanded, 0 generated, 1 states reached, 0 reopened, peak frontier 0"
        )
    }

    func testDescriptionOfAFailedSearch() {
        // Facts: 0=hasGun, 1=gunLoaded, 3=hasKey, 4=doorOpen.
        let openDoor = Action(
            name: "openDoor",
            preconditions: BooleanWorldState.facts([(3, true)]),
            effects: BooleanWorldState.facts([(4, true)])
        )
        let start = BooleanWorldState.facts([(0, false), (1, false), (3, false), (4, false)])
        let goal = BooleanWorldState.facts([(0, true), (4, true)])

        let report = GOAPPlanner<BooleanWorldState>()
            .search(from: start, goal: goal, actions: [pickup, load, openDoor])

        XCTAssertEqual(
            report.description,
            "no plan: goal unreachable; "
                + "3 expanded, 2 generated, 3 states reached, 0 reopened, peak frontier 1; "
                + "closest after pickupGun, remaining distance 1; never applicable: openDoor"
        )
    }

    func testDescriptionWhenNoActionHelps() {
        let report = GOAPPlanner<BooleanWorldState>(maxNodes: 0)
            .search(from: unarmed, goal: enemyDead, actions: [pickup])

        XCTAssertEqual(
            report.description,
            "no plan: node limit reached; "
                + "0 expanded, 0 generated, 1 states reached, 0 reopened, peak frontier 1; "
                + "no action brings the goal nearer than the start, remaining distance 1"
        )
    }

    func testFailureDescriptions() {
        XCTAssertEqual(GOAPSearchFailure.unreachable.description, "goal unreachable")
        XCTAssertEqual(GOAPSearchFailure.nodeLimitReached.description, "node limit reached")
    }
}
