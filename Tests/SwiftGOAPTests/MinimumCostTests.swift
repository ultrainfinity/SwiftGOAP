import XCTest
@testable import SwiftGOAP

/// `GOAPAction.minimumCost` is a lower bound on `cost(in:)`. The planner
/// checks every step against it — stopping for a cost below it in a debug
/// build only — and uses it to skip goals that cannot win under `.maxUtility`.
final class MinimumCostTests: XCTestCase {
    typealias Prim = BasicAction<BooleanWorldState>

    /// An action whose cost depends on fact 0 and which may declare a bound.
    private struct Travel: GOAPAction {
        typealias State = BooleanWorldState
        let name: String
        let cost: Int
        let preconditions: BooleanWorldState
        let effects: BooleanWorldState
        let near: Int
        let far: Int
        let minimumCost: Int

        func cost(in state: BooleanWorldState) -> Int {
            state.get(0) == true ? near : far
        }
    }

    /// An action that declares nothing beyond the protocol's requirements.
    private struct Plain: GOAPAction {
        typealias State = BooleanWorldState
        let name: String
        let cost: Int
        let preconditions: BooleanWorldState
        let effects: BooleanWorldState
    }

    private func travel(near: Int, far: Int, minimumCost: Int) -> Travel {
        Travel(
            name: "travel", cost: 5,
            preconditions: BooleanWorldState(),
            effects: BooleanWorldState.facts([(1, true)]),
            near: near, far: far, minimumCost: minimumCost
        )
    }

    // MARK: - What each action type declares

    func testDefaultBoundPromisesNothing() {
        let action = Plain(
            name: "plain", cost: 7,
            preconditions: BooleanWorldState(),
            effects: BooleanWorldState.facts([(0, true)])
        )
        XCTAssertEqual(action.minimumCost, 0)
    }

    func testBasicActionBoundIsItsCost() {
        let action = Prim(
            name: "basic", cost: 4,
            preconditions: BooleanWorldState(),
            effects: BooleanWorldState.facts([(0, true)])
        )
        XCTAssertEqual(action.minimumCost, 4)
    }

    func testSubPlannerBoundFollowsItsCostKind() {
        let effects = BooleanWorldState.facts([(0, true)])
        let child = Prim(name: "child", preconditions: BooleanWorldState(), effects: effects)

        let fixed = GOAPSubPlanner<Prim>(
            name: "fixed", cost: 3,
            preconditions: BooleanWorldState(), effects: effects,
            children: [.primitive(child)]
        )
        let dynamic = GOAPSubPlanner<Prim>(
            name: "dynamic", cost: 3, dynamicCost: { _ in 2 },
            preconditions: BooleanWorldState(), effects: effects,
            children: [.primitive(child)]
        )
        let bounded = GOAPSubPlanner<Prim>(
            name: "bounded", cost: 3, dynamicCost: { _ in 2 }, minimumCost: 2,
            preconditions: BooleanWorldState(), effects: effects,
            children: [.primitive(child)]
        )

        XCTAssertEqual(fixed.minimumCost, 3)      // the cost never changes
        XCTAssertEqual(dynamic.minimumCost, 0)    // nothing was promised
        XCTAssertEqual(bounded.minimumCost, 2)
    }

    func testEverySubPlannerInitializerTakesTheBound() {
        let effects = BooleanWorldState.facts([(0, true)])
        let child = Prim(name: "child", preconditions: BooleanWorldState(), effects: effects)
        let children: [GOAPTask<Prim>] = [.primitive(child)]

        let a = GOAPSubPlanner<Prim>(
            name: "a", dynamicCost: { _ in 6 }, minimumCost: 6,
            preconditions: BooleanWorldState(), effects: effects,
            childrenFor: { _ in children }, subGoal: { _ in effects }
        )
        let b = GOAPSubPlanner<Prim>(
            name: "b", dynamicCost: { _ in 6 }, minimumCost: 6,
            preconditions: BooleanWorldState(), effects: effects,
            children: children, subGoal: { _ in effects }
        )
        let c = GOAPSubPlanner<Prim>(
            name: "c", dynamicCost: { _ in 6 }, minimumCost: 6,
            preconditions: BooleanWorldState(), effects: effects,
            children: children
        )
        let d = GOAPSubPlanner<Prim>(
            name: "d", dynamicCost: { _ in 6 }, minimumCost: 6,
            preconditions: BooleanWorldState(), effects: effects,
            childrenFor: { _ in children }
        )

        XCTAssertEqual([a, b, c, d].map(\.minimumCost), [6, 6, 6, 6])
    }

    func testTaskForwardsTheBound() {
        let effects = BooleanWorldState.facts([(0, true)])
        let child = Prim(name: "child", cost: 4, preconditions: BooleanWorldState(), effects: effects)
        let sub = GOAPSubPlanner<Prim>(
            name: "sub", cost: 9,
            preconditions: BooleanWorldState(), effects: effects,
            children: [.primitive(child)]
        )

        XCTAssertEqual(GOAPTask<Prim>.primitive(child).minimumCost, 4)
        XCTAssertEqual(GOAPTask<Prim>.subPlanner(sub).minimumCost, 9)
    }

    func testWrappedCompositeKeepsItsBound() {
        struct Composite: GOAPCompositeAction {
            let name = "composite"
            let cost = 5
            let minimumCost = 3
            let preconditions = BooleanWorldState()
            let effects = BooleanWorldState.facts([(0, true)])
            func cost(in state: BooleanWorldState) -> Int { 3 }
            func subActions(in state: BooleanWorldState) -> [Prim] {
                [Prim(name: "child", preconditions: BooleanWorldState(),
                      effects: BooleanWorldState.facts([(0, true)]))]
            }
        }
        XCTAssertEqual(GOAPSubPlanner(Composite()).minimumCost, 3)
    }

    func testExpandedCostPromisesNothing() {
        // Where the sub-goal already holds the expansion is empty and free.
        let effects = BooleanWorldState.facts([(0, true)])
        let child = Prim(name: "child", cost: 4, preconditions: BooleanWorldState(), effects: effects)
        let sub = GOAPSubPlanner<Prim>(
            name: "sub", cost: 9,
            preconditions: BooleanWorldState(), effects: effects,
            children: [.primitive(child)]
        )
        let planner = GOAPPlanner<BooleanWorldState>()
        let honest = sub.withExpandedCost(using: planner)

        XCTAssertEqual(honest.minimumCost, 0)
        XCTAssertEqual(honest.cost(in: BooleanWorldState.facts([(0, true)])), 0)
        XCTAssertEqual(honest.cost(in: BooleanWorldState.facts([(0, false)])), 4)
    }

    // MARK: - The check

    func testCostWithinBoundsIsAccepted() {
        let action = travel(near: 2, far: 9, minimumCost: 2)
        typealias Planner = GOAPPlanner<BooleanWorldState>

        XCTAssertNil(Planner.costViolation(of: action, cost: 2))
        XCTAssertNil(Planner.costViolation(of: action, cost: 9))
    }

    func testCostBelowTheBoundIsAViolation() {
        let action = travel(near: 1, far: 9, minimumCost: 2)

        XCTAssertEqual(
            GOAPPlanner<BooleanWorldState>.costViolation(of: action, cost: 1),
            "action 'travel' costs 1, below its minimumCost of 2"
        )
    }

    func testNegativeCostIsAViolationWhateverTheBound() {
        let unbounded = travel(near: -1, far: 9, minimumCost: 0)
        let negativeBound = travel(near: -1, far: 9, minimumCost: -5)
        typealias Planner = GOAPPlanner<BooleanWorldState>

        XCTAssertEqual(
            Planner.costViolation(of: unbounded, cost: -1),
            "action 'travel' has negative cost -1"
        )
        XCTAssertEqual(
            Planner.costViolation(of: negativeBound, cost: -1),
            "action 'travel' has negative cost -1"
        )
    }

    func testZeroCostIsAcceptedWithoutABound() {
        let free = Prim(
            name: "free", cost: 0,
            preconditions: BooleanWorldState(),
            effects: BooleanWorldState.facts([(1, true)])
        )
        XCTAssertNil(GOAPPlanner<BooleanWorldState>.costViolation(of: free, cost: 0))

        let plan = GOAPPlanner<BooleanWorldState>().plan(
            from: BooleanWorldState.facts([(1, false)]),
            goal: BooleanWorldState.facts([(1, true)]),
            actions: [free]
        )
        XCTAssertEqual(plan?.totalCost, 0)
    }

    func testViolationIsFoundThroughATask() {
        // The bound reaches the search through `GOAPTask` unchanged.
        let effects = BooleanWorldState.facts([(1, true)])
        let child = Prim(name: "child", preconditions: BooleanWorldState(), effects: effects)
        let sub = GOAPSubPlanner<Prim>(
            name: "sub", dynamicCost: { _ in 1 }, minimumCost: 4,
            preconditions: BooleanWorldState(), effects: effects,
            children: [.primitive(child)]
        )
        XCTAssertEqual(
            GOAPPlanner<BooleanWorldState>.costViolation(of: GOAPTask.subPlanner(sub), cost: 1),
            "action 'sub' costs 1, below its minimumCost of 4"
        )
    }

    // MARK: - A bound that cannot be true is rejected where it is declared

    func testSubPlannerBoundThatCanBeTrueIsAccepted() {
        typealias Sub = GOAPSubPlanner<Prim>

        XCTAssertNil(Sub.boundViolation(name: "s", cost: 3, minimumCost: 0, hasDynamicCost: false))
        XCTAssertNil(Sub.boundViolation(name: "s", cost: 3, minimumCost: 2, hasDynamicCost: false))
        XCTAssertNil(Sub.boundViolation(name: "s", cost: 3, minimumCost: 3, hasDynamicCost: false))
        // A dynamic cost may well stay above the fixed fallback.
        XCTAssertNil(Sub.boundViolation(name: "s", cost: 3, minimumCost: 8, hasDynamicCost: true))
        XCTAssertNil(Sub.boundViolation(name: "s", cost: 3, minimumCost: 0, hasDynamicCost: true))
    }

    func testSubPlannerBoundAboveAFixedCostIsAViolation() {
        XCTAssertEqual(
            GOAPSubPlanner<Prim>.boundViolation(name: "sp", cost: 1, minimumCost: 5, hasDynamicCost: false),
            "sub-planner 'sp' declares a minimumCost of 5, above its fixed cost of 1"
        )
    }

    func testNegativeSubPlannerBoundIsAViolation() {
        typealias Sub = GOAPSubPlanner<Prim>

        XCTAssertEqual(
            Sub.boundViolation(name: "a", cost: 1, minimumCost: -5, hasDynamicCost: false),
            "sub-planner 'a' declares a negative minimumCost (-5)"
        )
        XCTAssertEqual(
            Sub.boundViolation(name: "a", cost: 1, minimumCost: -5, hasDynamicCost: true),
            "sub-planner 'a' declares a negative minimumCost (-5)"
        )
    }

    func testWrappingACompositeDoesNotRejectItsBound() {
        // The bound is the composite's own declaration, not an argument of the
        // wrapping initializer. A negative one promises as much as 0 does.
        struct Composite: GOAPCompositeAction {
            let name = "composite"
            let cost = 5
            let minimumCost = -2
            let preconditions = BooleanWorldState()
            let effects = BooleanWorldState.facts([(0, true)])
            func subActions(in state: BooleanWorldState) -> [Prim] {
                [Prim(name: "child", preconditions: BooleanWorldState(),
                      effects: BooleanWorldState.facts([(0, true)]))]
            }
        }
        XCTAssertEqual(GOAPSubPlanner(Composite()).minimumCost, 0)
    }

    // MARK: - A cost below the bound outside a debug build

    /// A planner that behaves as every planner does in a release build.
    private var releasePlanner: GOAPPlanner<BooleanWorldState> {
        var planner = GOAPPlanner<BooleanWorldState>()
        planner.trapsOnCostBelowMinimum = false
        return planner
    }

    func testPlannerStopsForABrokenBoundOnlyWhereAssertionsAreOn() {
        XCTAssertEqual(GOAPPlanner<BooleanWorldState>().trapsOnCostBelowMinimum, assertionsAreEnabled)
        #if DEBUG
        XCTAssertTrue(assertionsAreEnabled)
        #endif
    }

    func testCostBelowTheBoundPlansWithTheCostAsReported() {
        // Costs 1 from the start state though it promised at least 2.
        let broken = travel(near: 9, far: 1, minimumCost: 2)
        let honest = travel(near: 9, far: 1, minimumCost: 0)
        let start = BooleanWorldState.facts([(0, false), (1, false)])
        let goal = BooleanWorldState.facts([(1, true)])

        let plan = releasePlanner.plan(from: start, goal: goal, actions: [broken])
        let expected = releasePlanner.plan(from: start, goal: goal, actions: [honest])

        XCTAssertEqual(plan?.actions.map(\.name), ["travel"])
        XCTAssertEqual(plan?.totalCost, 1)
        XCTAssertEqual(plan?.totalCost, expected?.totalCost)
    }

    func testCostBelowTheBoundStillFindsTheCheapestRoute() {
        // The broken action really is the cheaper way: the search takes it at
        // the cost it reported rather than charging it the bound it promised.
        let effects = BooleanWorldState.facts([(1, true)])
        let shortcut = Travel(
            name: "shortcut", cost: 5,
            preconditions: BooleanWorldState(), effects: effects,
            near: 9, far: 1, minimumCost: 6
        )
        let detour = Travel(
            name: "detour", cost: 3,
            preconditions: BooleanWorldState(), effects: effects,
            near: 3, far: 3, minimumCost: 3
        )
        let plan = releasePlanner.plan(
            from: BooleanWorldState.facts([(0, false), (1, false)]),
            goal: effects,
            actions: [detour, shortcut]
        )

        XCTAssertEqual(plan?.actions.map(\.name), ["shortcut"])
        XCTAssertEqual(plan?.totalCost, 1)
    }

    func testSubPlannerCostBelowItsBoundDoesNotStopTheHierarchy() {
        let effects = BooleanWorldState.facts([(1, true)])
        let child = Prim(name: "child", preconditions: BooleanWorldState(), effects: effects)
        let sub = GOAPSubPlanner<Prim>(
            name: "sub", dynamicCost: { _ in 1 }, minimumCost: 4,
            preconditions: BooleanWorldState(), effects: effects,
            children: [.primitive(child)]
        )
        let result = releasePlanner.planHierarchically(
            from: BooleanWorldState.facts([(1, false)]),
            goal: effects,
            tasks: [.subPlanner(sub)]
        )

        guard case .success(let plan) = result else {
            return XCTFail("expected a plan, got \(result)")
        }
        XCTAssertEqual(plan.flattened.actions.map(\.name), ["child"])
    }

    func testMaxUtilityWithABrokenBoundStillChoosesAGoal() {
        // Where a broken bound shows in a release build. "high" is planned
        // first and scores 4 - 3 = 1. The cheapest step is declared to cost
        // 3, so "low" could score at most 3 - 3 = 0 and is skipped without a
        // search — though travelling really costs 1, and with it "low" would
        // have scored 2 and won.
        let long = Travel(
            name: "long", cost: 3,
            preconditions: BooleanWorldState(),
            effects: BooleanWorldState.facts([(2, true)]),
            near: 3, far: 3, minimumCost: 3
        )
        let goals: [GOAPGoal<BooleanWorldState>] = [
            GOAPGoal(name: "low", conditions: BooleanWorldState.facts([(1, true)]), priority: 3),
            GOAPGoal(name: "high", conditions: BooleanWorldState.facts([(2, true)]), priority: 4),
        ]
        let start = BooleanWorldState.facts([(0, false), (1, false), (2, false)])

        let broken = travel(near: 9, far: 1, minimumCost: 5)
        let chosen = releasePlanner.plan(
            from: start, goals: goals, actions: [long, broken], selectingBy: .maxUtility
        )

        // A goal is chosen and its plan is sound; it is not the better goal.
        XCTAssertEqual(chosen?.goal.name, "high")
        XCTAssertEqual(chosen?.plan.actions.map(\.name), ["long"])
        XCTAssertEqual(
            releasePlanner.plan(from: start, goal: goals[0], actions: [broken])?.totalCost, 1
        )

        // The same costs under a bound that holds: "low" is searched and wins.
        let honest = travel(near: 9, far: 1, minimumCost: 1)
        let fair = releasePlanner.plan(
            from: start, goals: goals, actions: [long, honest], selectingBy: .maxUtility
        )
        XCTAssertEqual(fair?.goal.name, "low")
    }

    func testDynamicCostThatRespectsItsBoundPlansAsBefore() {
        let action = travel(near: 2, far: 9, minimumCost: 2)
        let planner = GOAPPlanner<BooleanWorldState>()
        let goal = BooleanWorldState.facts([(1, true)])

        let near = planner.plan(from: BooleanWorldState.facts([(0, true), (1, false)]), goal: goal, actions: [action])
        let far = planner.plan(from: BooleanWorldState.facts([(0, false), (1, false)]), goal: goal, actions: [action])

        XCTAssertEqual(near?.totalCost, 2)
        XCTAssertEqual(far?.totalCost, 9)
    }

    func testHierarchyPlansWithBoundedSubPlanner() {
        let effects = BooleanWorldState.facts([(1, true)])
        let child = Prim(name: "child", cost: 2, preconditions: BooleanWorldState(), effects: effects)
        let sub = GOAPSubPlanner<Prim>(
            name: "sub", dynamicCost: { $0.get(0) == true ? 3 : 6 }, minimumCost: 3,
            preconditions: BooleanWorldState(), effects: effects,
            children: [.primitive(child)]
        )
        let result = GOAPPlanner<BooleanWorldState>().planHierarchically(
            from: BooleanWorldState.facts([(0, false), (1, false)]),
            goal: effects,
            tasks: [.subPlanner(sub)]
        )
        XCTAssertEqual(try? result.get().flattened.actions.map(\.name), ["child"])
    }

    // MARK: - Skipping goals under .maxUtility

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

    // Facts: 0=fed, 1=rich.
    private func survival(_ counter: Counter) -> [Counted] {
        [
            Counted(name: "eat", cost: 1,
                    preconditions: BooleanWorldState.facts([(0, false)]),
                    effects: BooleanWorldState.facts([(0, true)]), counter: counter),
            Counted(name: "work", cost: 8,
                    preconditions: BooleanWorldState.facts([(1, false)]),
                    effects: BooleanWorldState.facts([(1, true)]), counter: counter),
        ]
    }

    private func goal(_ name: String, fact: Int, priority: Int) -> GOAPGoal<BooleanWorldState> {
        GOAPGoal(name: name, conditions: BooleanWorldState.facts([(fact, true)]), priority: priority)
    }

    private let hungryAndPoor = BooleanWorldState.facts([(0, false), (1, false)])

    func testGoalThatCannotWinIsNotPlanned() {
        let planner = GOAPPlanner<BooleanWorldState>()
        let eat = goal("eat", fact: 0, priority: 5)    // scores 5 - 1 = 4

        let alone = Counter()
        _ = planner.plan(from: hungryAndPoor, goals: [eat], actions: survival(alone), selectingBy: .maxUtility)

        // Getting rich can score at most 4 - 1 = 3, less than the 4 in hand.
        let withLoser = Counter()
        let result = planner.plan(
            from: hungryAndPoor,
            goals: [eat, goal("rich", fact: 1, priority: 4)],
            actions: survival(withLoser),
            selectingBy: .maxUtility
        )

        XCTAssertEqual(result?.goal.name, "eat")
        XCTAssertEqual(withLoser.value, alone.value, "the second goal should not have been searched")
    }

    func testGoalThatCouldWinIsStillPlanned() {
        let planner = GOAPPlanner<BooleanWorldState>()
        let eat = goal("eat", fact: 0, priority: 5)

        let alone = Counter()
        _ = planner.plan(from: hungryAndPoor, goals: [eat], actions: survival(alone), selectingBy: .maxUtility)

        // 20 - 1 = 19 could beat 4, so the search has to run; it finds 20 - 8.
        let withContender = Counter()
        let result = planner.plan(
            from: hungryAndPoor,
            goals: [eat, goal("rich", fact: 1, priority: 20)],
            actions: survival(withContender),
            selectingBy: .maxUtility
        )

        XCTAssertEqual(result?.goal.name, "rich")
        XCTAssertGreaterThan(withContender.value, alone.value)
    }

    func testSatisfiedGoalIsNotSkippedForTheCostItDoesNotHave() {
        // "fed" already holds, so it scores its full priority of 5. Taking the
        // cheapest action off it (5 - 3 = 2) would wrongly lose to the 4 in hand.
        let work = Prim(name: "work", cost: 3,
                        preconditions: BooleanWorldState.facts([(1, false)]),
                        effects: BooleanWorldState.facts([(1, true)]))
        let fedAndPoor = BooleanWorldState.facts([(0, true), (1, false)])

        let result = GOAPPlanner<BooleanWorldState>().plan(
            from: fedAndPoor,
            goals: [goal("rich", fact: 1, priority: 7), goal("fed", fact: 0, priority: 5)],
            actions: [work],
            selectingBy: .maxUtility
        )

        XCTAssertEqual(result?.goal.name, "fed")
        XCTAssertEqual(result?.plan.isEmpty, true)
    }

    func testEarlierGoalStillWinsATie() {
        // Both score 4; the one listed first is kept, as it was before.
        let eat = Prim(name: "eat", cost: 1,
                       preconditions: BooleanWorldState.facts([(0, false)]),
                       effects: BooleanWorldState.facts([(0, true)]))
        let beg = Prim(name: "beg", cost: 1,
                       preconditions: BooleanWorldState.facts([(1, false)]),
                       effects: BooleanWorldState.facts([(1, true)]))
        let planner = GOAPPlanner<BooleanWorldState>()
        let fed = goal("fed", fact: 0, priority: 5)
        let rich = goal("rich", fact: 1, priority: 5)

        XCTAssertEqual(
            planner.plan(from: hungryAndPoor, goals: [fed, rich], actions: [eat, beg], selectingBy: .maxUtility)?.goal.name,
            "fed"
        )
        XCTAssertEqual(
            planner.plan(from: hungryAndPoor, goals: [rich, fed], actions: [eat, beg], selectingBy: .maxUtility)?.goal.name,
            "rich"
        )
    }

    func testMaxUtilityMatchesPlanningEveryGoal() {
        var rng = PropertyBasedTests.SplitMix64(state: 0xB0_0F_D1CE_2026)
        let numFacts = 7
        let planner = GOAPPlanner<BooleanWorldState>(maxNodes: 5_000)
        var chosen = 0

        for iteration in 0..<300 {
            // Every third problem has free actions, where only the priority
            // itself bounds a goal's score.
            let cheapest = iteration % 3 == 0 ? 0 : 1
            var actions: [Prim] = []
            for i in 0..<Int.random(in: 2...7, using: &rng) {
                var pre: [(Int, Bool)] = []
                var eff: [(Int, Bool)] = []
                for fact in 0..<numFacts {
                    if Int.random(in: 0..<4, using: &rng) == 0 { pre.append((fact, Bool.random(using: &rng))) }
                    if Int.random(in: 0..<4, using: &rng) == 0 { eff.append((fact, Bool.random(using: &rng))) }
                }
                actions.append(Prim(
                    name: "a\(i)",
                    cost: Int.random(in: cheapest...5, using: &rng),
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
                // A narrow priority range makes ties and near-misses common.
                goals.append(GOAPGoal(
                    name: "g\(g)",
                    conditions: BooleanWorldState.facts(facts),
                    priority: Int.random(in: 0...6, using: &rng)
                ))
            }

            // The rule as it was before goals could be skipped.
            var expected: (goal: GOAPGoal<BooleanWorldState>, plan: GOAPPlan<Prim>)?
            var bestScore = Int.min
            for goal in goals {
                guard let plan = planner.plan(from: start, goal: goal.conditions, actions: actions) else { continue }
                let score = goal.priority - plan.totalCost
                if score > bestScore {
                    bestScore = score
                    expected = (goal, plan)
                }
            }

            let actual = planner.plan(from: start, goals: goals, actions: actions, selectingBy: .maxUtility)
            let context = "iteration \(iteration)"
            XCTAssertEqual(actual?.goal.name, expected?.goal.name, context)
            XCTAssertEqual(actual?.plan.actions.map(\.name), expected?.plan.actions.map(\.name), context)
            if actual != nil { chosen += 1 }
        }

        XCTAssertGreaterThan(chosen, 100)
    }
}
