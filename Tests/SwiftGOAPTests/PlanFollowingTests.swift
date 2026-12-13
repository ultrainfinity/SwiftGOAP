import XCTest
@testable import SwiftGOAP

/// `GOAPPlan.resumeIndex` answers "given the world as it is now, which action
/// of this plan is the first one still needed?" — and `replayed` re-simulates
/// what is left from the state actually observed.
final class PlanFollowingTests: XCTestCase {
    typealias Action = BasicAction<BooleanWorldState>

    // MARK: - Fixtures

    // Facts: 0=hasGun, 1=gunLoaded, 2=enemyDead, 3=hasAmmo, 5=unrelated
    private let pickup = Action(
        name: "pickupGun",
        preconditions: BooleanWorldState.facts([(0, false)]),
        effects: BooleanWorldState.facts([(0, true)])
    )
    private let load = Action(
        name: "loadGun",
        preconditions: BooleanWorldState.facts([(0, true), (1, false), (3, true)]),
        effects: BooleanWorldState.facts([(1, true)])
    )
    private let shoot = Action(
        name: "shootEnemy",
        preconditions: BooleanWorldState.facts([(0, true), (1, true)]),
        effects: BooleanWorldState.facts([(1, false), (2, true)])
    )
    private let enemyDead = BooleanWorldState.facts([(2, true)])

    private func world(gun: Bool, loaded: Bool, dead: Bool = false, ammo: Bool = true) -> BooleanWorldState {
        BooleanWorldState.facts([(0, gun), (1, loaded), (2, dead), (3, ammo)])
    }

    private func combatPlan() -> GOAPPlan<Action> {
        let plan = GOAPPlanner<BooleanWorldState>().plan(
            from: world(gun: false, loaded: false),
            goal: enemyDead,
            actions: [pickup, load, shoot]
        )
        return plan!
    }

    // MARK: - resumeIndex follows the world

    func testResumesAtTheStartWhenNothingIsDone() {
        let plan = combatPlan()
        XCTAssertEqual(plan.actions.map(\.name), ["pickupGun", "loadGun", "shootEnemy"])
        XCTAssertEqual(plan.resumeIndex(from: world(gun: false, loaded: false), goal: enemyDead), 0)
    }

    func testAdvancesAsTheWorldShowsEachActionDone() {
        let plan = combatPlan()
        XCTAssertEqual(plan.resumeIndex(from: world(gun: true, loaded: false), goal: enemyDead), 1)
        XCTAssertEqual(plan.resumeIndex(from: world(gun: true, loaded: true), goal: enemyDead), 2)
    }

    func testReturnsCountWhenTheGoalHolds() {
        let plan = combatPlan()
        XCTAssertEqual(plan.resumeIndex(from: world(gun: true, loaded: false, dead: true), goal: enemyDead), 3)
        // The goal holding is all that matters, however the rest looks.
        XCTAssertEqual(plan.resumeIndex(from: world(gun: false, loaded: false, dead: true), goal: enemyDead), 3)
    }

    func testJumpsAheadWhenTheWorldGetsThereByItself() {
        // Someone handed over a loaded gun: two actions are skipped at once.
        let plan = combatPlan()
        XCTAssertEqual(plan.resumeIndex(from: world(gun: true, loaded: true), goal: enemyDead), 2)
    }

    func testFallsBackWhenProgressIsUndone() {
        let plan = combatPlan()
        // Loaded, then unloaded again: back to loading.
        XCTAssertEqual(plan.resumeIndex(from: world(gun: true, loaded: false), goal: enemyDead), 1)
        // The gun is gone altogether: back to the start.
        XCTAssertEqual(plan.resumeIndex(from: world(gun: false, loaded: false), goal: enemyDead), 0)
    }

    func testIsNilWhenNothingLeftOfThePlanWorks() {
        // Armed but out of ammo: can't load, can't shoot unloaded, and can't
        // start over by picking up a gun that is already in hand.
        let plan = combatPlan()
        XCTAssertNil(plan.resumeIndex(from: world(gun: true, loaded: false, ammo: false), goal: enemyDead))
    }

    func testFactsThePlanDoesNotMentionDoNotMatter() {
        let plan = combatPlan()
        var state = world(gun: true, loaded: false)
        state.set(5, to: true)
        XCTAssertEqual(plan.resumeIndex(from: state, goal: enemyDead), 1)
        state.set(5, to: false)
        XCTAssertEqual(plan.resumeIndex(from: state, goal: enemyDead), 1)
    }

    func testLatestPlaceWinsWhenSeveralWork() {
        // Neither action has a precondition, and only the second is needed for
        // the goal: both "from the first" and "from the second" work.
        let a = Action(name: "a", preconditions: BooleanWorldState(), effects: BooleanWorldState.facts([(0, true)]))
        let b = Action(name: "b", preconditions: BooleanWorldState(), effects: BooleanWorldState.facts([(1, true)]))
        let s0 = BooleanWorldState.facts([(0, false), (1, false)])
        let s1 = s0.applying(a.effects)
        let plan = GOAPPlan(actions: [a, b], states: [s0, s1, s1.applying(b.effects)])

        XCTAssertEqual(plan.resumeIndex(from: s0, goal: BooleanWorldState.facts([(1, true)])), 1)
    }

    func testEmptyPlan() {
        let done = world(gun: false, loaded: false, dead: true)
        let plan = GOAPPlan<Action>(actions: [], states: [done])

        XCTAssertEqual(plan.resumeIndex(from: done, goal: enemyDead), 0)
        XCTAssertNil(plan.resumeIndex(from: world(gun: false, loaded: false), goal: enemyDead))
    }

    func testGoalOverload() {
        let plan = combatPlan()
        let goal = GOAPGoal<BooleanWorldState>(name: "kill", conditions: enemyDead, priority: 3)
        XCTAssertEqual(plan.resumeIndex(from: world(gun: true, loaded: false), goal: goal), 1)
    }

    // MARK: - Relative effects

    private func potionPlan() -> (plan: GOAPPlan<BasicAction<ReferenceRichWorldState>>, goal: [String: StateCondition]) {
        let drink = BasicAction<ReferenceRichWorldState>(
            name: "drinkPotion",
            preconditions: ["potions": .greaterThan(0)],
            effects: ["health": .add(30), "potions": .subtract(1)]
        )
        let goal: [String: StateCondition] = ["health": .greaterThanOrEqual(100)]
        let plan = GOAPPlanner<ReferenceRichWorldState>().plan(
            from: ReferenceRichWorldState(["health": 20, "potions": 5]), goal: goal, actions: [drink]
        )
        return (plan!, goal)
    }

    func testRepeatedActionAdvancesOneAtATime() {
        let (plan, goal) = potionPlan()
        XCTAssertEqual(plan.count, 3)    // 20 → 50 → 80 → 110

        XCTAssertEqual(plan.resumeIndex(from: ReferenceRichWorldState(["health": 20, "potions": 5]), goal: goal), 0)
        XCTAssertEqual(plan.resumeIndex(from: ReferenceRichWorldState(["health": 50, "potions": 4]), goal: goal), 1)
        XCTAssertEqual(plan.resumeIndex(from: ReferenceRichWorldState(["health": 80, "potions": 3]), goal: goal), 2)
        XCTAssertEqual(plan.resumeIndex(from: ReferenceRichWorldState(["health": 110, "potions": 2]), goal: goal), 3)
    }

    func testPartialProgressCountsOnlyOnceItIsEnough() {
        let (plan, goal) = potionPlan()
        // 30 + 2 × 30 = 90 falls short: all three drinks are still needed.
        XCTAssertEqual(plan.resumeIndex(from: ReferenceRichWorldState(["health": 30, "potions": 5]), goal: goal), 0)
        // 45 + 2 × 30 = 105 is enough: the first drink no longer is.
        XCTAssertEqual(plan.resumeIndex(from: ReferenceRichWorldState(["health": 45, "potions": 5]), goal: goal), 1)
    }

    func testRunningOutOfAResourceBreaksThePlan() {
        let (plan, goal) = potionPlan()
        // One potion left: neither one more drink (80) nor two (no potion for
        // the second) gets to 100.
        XCTAssertNil(plan.resumeIndex(from: ReferenceRichWorldState(["health": 50, "potions": 1]), goal: goal))
    }

    // MARK: - Any WorldState

    /// A state with no pinning and no bit tricks: a single counter.
    private struct Counter: WorldState {
        var value: Int
        func satisfies(_ minimum: Int) -> Bool { value >= minimum }
        func applying(_ delta: Int) -> Counter { Counter(value: value + delta) }
        func heuristicDistance(to minimum: Int) -> Int { max(0, minimum - value) }
    }

    func testWorksWithAPlainWorldState() {
        let step = BasicAction<Counter>(name: "step", preconditions: 0, effects: 2)
        let plan = GOAPPlanner<Counter>().plan(from: Counter(value: 0), goal: 6, actions: [step])!
        XCTAssertEqual(plan.count, 3)

        XCTAssertEqual(plan.resumeIndex(from: Counter(value: 0), goal: 6), 0)
        XCTAssertEqual(plan.resumeIndex(from: Counter(value: 3), goal: 6), 1)
        XCTAssertEqual(plan.resumeIndex(from: Counter(value: 4), goal: 6), 2)
        XCTAssertEqual(plan.resumeIndex(from: Counter(value: 9), goal: 6), 3)
        XCTAssertNil(plan.resumeIndex(from: Counter(value: -1), goal: 6))
    }

    // MARK: - replayed

    func testReplayedFromTheStartIsThePlan() {
        let plan = combatPlan()
        let replayed = plan.replayed(from: plan.states[0])

        XCTAssertEqual(replayed?.actions.map(\.name), plan.actions.map(\.name))
        XCTAssertEqual(replayed?.states, plan.states)
    }

    func testReplayedFromAnIndexKeepsTheRest() {
        let plan = combatPlan()
        var observed = world(gun: true, loaded: false)
        observed.set(5, to: true)    // something the plan never predicted

        let rest = plan.replayed(from: observed, startingAt: 1)

        XCTAssertEqual(rest?.actions.map(\.name), ["loadGun", "shootEnemy"])
        XCTAssertEqual(rest?.states.first, observed)
        XCTAssertEqual(rest?.states.count, 3)
        // The unpredicted fact is carried through the new trajectory.
        XCTAssertEqual(rest?.states.last?.get(5), true)
        XCTAssertEqual(rest?.states.last?.satisfies(enemyDead), true)
    }

    func testReplayedIsNilWhenAPreconditionFails() {
        let plan = combatPlan()
        XCTAssertNil(plan.replayed(from: world(gun: true, loaded: false, ammo: false), startingAt: 1))
        XCTAssertNil(plan.replayed(from: world(gun: true, loaded: false)))    // can't pick up twice
    }

    func testReplayedAtCountIsEmpty() {
        let plan = combatPlan()
        let state = world(gun: true, loaded: false, dead: true)
        let rest = plan.replayed(from: state, startingAt: plan.count)

        XCTAssertEqual(rest?.isEmpty, true)
        XCTAssertEqual(rest?.states, [state])
    }

    func testReplayedGivesTheCostOfWhatIsLeft() {
        // Cheap when fact 0 is set, dear when it is not.
        struct Conditional: GOAPAction {
            typealias State = BooleanWorldState
            let name: String
            let cost = 1
            let preconditions: BooleanWorldState
            let effects: BooleanWorldState
            func cost(in state: BooleanWorldState) -> Int { state.get(0) == true ? 1 : 10 }
        }
        let first = Conditional(name: "first", preconditions: BooleanWorldState(),
                                effects: BooleanWorldState.facts([(1, true)]))
        let second = Conditional(name: "second", preconditions: BooleanWorldState.facts([(1, true)]),
                                 effects: BooleanWorldState.facts([(2, true)]))
        let dear = BooleanWorldState.facts([(0, false), (1, false), (2, false)])
        let plan = GOAPPlanner<BooleanWorldState>().plan(
            from: dear, goal: BooleanWorldState.facts([(2, true)]), actions: [first, second]
        )!
        XCTAssertEqual(plan.totalCost, 20)

        // Fact 0 turned on while the first action ran: the rest is cheap now.
        let cheap = BooleanWorldState.facts([(0, true), (1, true), (2, false)])
        XCTAssertEqual(plan.replayed(from: cheap, startingAt: 1)?.totalCost, 1)
    }

    // MARK: - Consistency with the planner

    func testEveryPlannedStateResumesAtOrAfterItsOwnStep() {
        var rng = PropertyBasedTests.SplitMix64(state: 0x0F0_110_3_2026)
        let numFacts = 7
        var planned = 0

        for iteration in 0..<300 {
            var actions: [Action] = []
            for i in 0..<Int.random(in: 2...7, using: &rng) {
                var pre: [(Int, Bool)] = []
                var eff: [(Int, Bool)] = []
                for fact in 0..<numFacts {
                    if Int.random(in: 0..<4, using: &rng) == 0 { pre.append((fact, Bool.random(using: &rng))) }
                    if Int.random(in: 0..<4, using: &rng) == 0 { eff.append((fact, Bool.random(using: &rng))) }
                }
                actions.append(Action(name: "a\(i)", cost: Int.random(in: 1...4, using: &rng),
                                      preconditions: BooleanWorldState.facts(pre),
                                      effects: BooleanWorldState.facts(eff)))
            }
            let start = BooleanWorldState.facts((0..<numFacts).map { ($0, Bool.random(using: &rng)) })
            var goalFacts: [(Int, Bool)] = []
            for fact in 0..<numFacts where Int.random(in: 0..<3, using: &rng) == 0 {
                goalFacts.append((fact, Bool.random(using: &rng)))
            }
            let goal = BooleanWorldState.facts(goalFacts)

            guard let plan = GOAPPlanner<BooleanWorldState>(maxNodes: 5_000)
                .plan(from: start, goal: goal, actions: actions) else { continue }
            planned += 1
            let context = "iteration \(iteration)"

            for (i, state) in plan.states.enumerated() {
                // From the state the plan predicts at step i, the plan resumes
                // at i or later — never earlier, and never "no longer fits".
                guard let index = plan.resumeIndex(from: state, goal: goal) else {
                    XCTFail("\(context): no resume index at step \(i)")
                    continue
                }
                XCTAssertGreaterThanOrEqual(index, i, context)
                XCTAssertLessThanOrEqual(index, plan.count, context)

                // Replaying from there reproduces the predicted trajectory,
                // and what the index points at really reaches the goal.
                XCTAssertEqual(plan.replayed(from: state, startingAt: i)?.states, Array(plan.states[i...]), context)
                XCTAssertEqual(
                    plan.replayed(from: state, startingAt: index)?.states.last?.satisfies(goal), true, context
                )
            }
            XCTAssertEqual(plan.resumeIndex(from: plan.states[plan.count], goal: goal), plan.count, context)
        }

        XCTAssertGreaterThan(planned, 100)
    }

    // MARK: - What a call costs

    private final class Calls: @unchecked Sendable {
        var satisfies = 0
        var applying = 0
    }

    /// A `ReferenceRichWorldState` that counts the calls made on it and its successors.
    private struct Watched: WorldState {
        var base: ReferenceRichWorldState
        let calls: Calls

        static func == (lhs: Watched, rhs: Watched) -> Bool { lhs.base == rhs.base }
        func hash(into hasher: inout Hasher) { hasher.combine(base) }

        func satisfies(_ conditions: ReferenceRichWorldState.Conditions) -> Bool {
            calls.satisfies += 1
            return base.satisfies(conditions)
        }
        func applying(_ effects: ReferenceRichWorldState.Effects) -> Watched {
            calls.applying += 1
            return Watched(base: base.applying(effects), calls: calls)
        }
        func heuristicDistance(to conditions: ReferenceRichWorldState.Conditions) -> Int {
            base.heuristicDistance(to: conditions)
        }
    }

    private func plan(of actions: [BasicAction<Watched>], from start: Watched) -> GOAPPlan<BasicAction<Watched>> {
        var states = [start]
        for action in actions { states.append(states[states.count - 1].applying(action.effects)) }
        return GOAPPlan(actions: actions, states: states)
    }

    func testPlanWhoseStepsDependOnEachOtherIsCheckedInLinearTime() {
        // Step i needs `step == i`, so a remainder started anywhere but at the
        // right place fails on its first action.
        let length = 200
        let calls = Calls()
        let steps = (0..<length).map { i in
            BasicAction<Watched>(
                name: "step\(i)",
                preconditions: ["step": .equals(.integer(i))],
                effects: ["step": .set(.integer(i + 1))]
            )
        }
        let chain = plan(of: steps, from: Watched(base: ReferenceRichWorldState(["step": 0]), calls: calls))
        let goal: ReferenceRichWorldState.Conditions = ["step": .equals(.integer(length))]

        calls.satisfies = 0
        calls.applying = 0
        let index = chain.resumeIndex(from: Watched(base: ReferenceRichWorldState(["step": 1]), calls: calls), goal: goal)
        XCTAssertEqual(index, 1)
        XCTAssertLessThanOrEqual(calls.satisfies + calls.applying, 3 * length)

        // A plan that no longer fits is dismissed more cheaply still.
        calls.satisfies = 0
        calls.applying = 0
        XCTAssertNil(chain.resumeIndex(from: Watched(base: ReferenceRichWorldState(["step": -1]), calls: calls), goal: goal))
        XCTAssertLessThanOrEqual(calls.satisfies + calls.applying, 2 * length)
    }

    func testPlanOfOneRepeatedActionStaysWithinTheDocumentedBound() {
        // Every remainder of a repeated action can run, so each is replayed to
        // its end: the quadratic case the documentation describes.
        let length = 50
        let calls = Calls()
        let drink = BasicAction<Watched>(name: "drink", preconditions: [:], effects: ["water": .add(1)])
        let drinks = plan(
            of: Array(repeating: drink, count: length),
            from: Watched(base: ReferenceRichWorldState(["water": 0]), calls: calls)
        )
        let goal: ReferenceRichWorldState.Conditions = ["water": .greaterThanOrEqual(Double(length))]

        for observed in [1, -1] {
            calls.satisfies = 0
            calls.applying = 0
            let index = drinks.resumeIndex(
                from: Watched(base: ReferenceRichWorldState(["water": .integer(observed)]), calls: calls), goal: goal
            )
            XCTAssertEqual(index, observed == 1 ? 1 : nil)
            XCTAssertLessThanOrEqual(calls.applying, length * (length + 1) / 2)
            XCTAssertLessThanOrEqual(calls.satisfies, (length + 1) * (length + 2) / 2)
        }
    }

    // MARK: - GOAPGoal.isSatisfied

    func testGoalIsSatisfied() {
        let goal = GOAPGoal<BooleanWorldState>(name: "kill", conditions: enemyDead)
        XCTAssertFalse(goal.isSatisfied(by: world(gun: true, loaded: true)))
        XCTAssertTrue(goal.isSatisfied(by: world(gun: false, loaded: false, dead: true)))
    }
}
