import XCTest
@testable import SwiftGOAP

final class HierarchicalPlanningTests: XCTestCase {

    typealias Prim = BasicAction<BooleanWorldState>
    typealias Step = GOAPHierarchicalPlan<Prim>.Step

    // Facts: 0=hasGun, 1=gunLoaded, 2=enemyDead, 3=atCover, 4=reported
    private func fact(_ pairs: [(Int, Bool)]) -> BooleanWorldState {
        BooleanWorldState.facts(pairs)
    }

    private let pickup = Prim(
        name: "pickupGun",
        preconditions: BooleanWorldState.facts([(0, false)]),
        effects: BooleanWorldState.facts([(0, true)])
    )
    private let load = Prim(
        name: "loadGun",
        preconditions: BooleanWorldState.facts([(0, true), (1, false)]),
        effects: BooleanWorldState.facts([(1, true)])
    )
    private let shoot = Prim(
        name: "shootEnemy",
        preconditions: BooleanWorldState.facts([(0, true), (1, true)]),
        effects: BooleanWorldState.facts([(1, false), (2, true)])
    )
    private let takeCover = Prim(
        name: "takeCover",
        preconditions: BooleanWorldState.facts([(3, false)]),
        effects: BooleanWorldState.facts([(3, true)])
    )
    private let radioIn = Prim(
        name: "radioIn",
        preconditions: BooleanWorldState.facts([(2, true)]),
        effects: BooleanWorldState.facts([(4, true)])
    )

    /// "engage": the enemy ends up dead, however the gun gets ready.
    private func engage(cost: Int = 3, children: [GOAPTask<Prim>]? = nil) -> GOAPSubPlanner<Prim> {
        GOAPSubPlanner(
            name: "engage",
            cost: cost,
            preconditions: BooleanWorldState.facts([(3, true)]),
            effects: BooleanWorldState.facts([(2, true)]),
            children: children ?? [.primitive(pickup), .primitive(load), .primitive(shoot)]
        )
    }

    private let allClear = BooleanWorldState.facts([
        (0, false), (1, false), (2, false), (3, false), (4, false),
    ])

    private let planner = GOAPPlanner<BooleanWorldState>()

    /// "p:name" for primitive steps, "s:name" for sub-plans.
    private func shape(_ plan: GOAPHierarchicalPlan<Prim>) -> [String] {
        plan.steps.map {
            switch $0 {
            case .primitive(let action): return "p:" + action.name
            case .subPlan(let sub, _):   return "s:" + sub.name
            }
        }
    }

    private func agentTasks() -> [GOAPTask<Prim>] {
        [.primitive(takeCover), .subPlanner(engage()), .primitive(radioIn)]
    }

    private func solve(
        _ tasks: [GOAPTask<Prim>],
        goal: BooleanWorldState = BooleanWorldState.facts([(4, true)]),
        from start: BooleanWorldState? = nil,
        maxDepth: Int = 16
    ) -> Result<GOAPHierarchicalPlan<Prim>, GOAPHierarchyError> {
        planner.planHierarchically(from: start ?? allClear, goal: goal, tasks: tasks, maxDepth: maxDepth)
    }

    // MARK: - conditions(pinning:)

    func testBooleanPinningKeepsMaskAndBits() {
        let after = fact([(0, true), (1, false), (2, true)])
        let effects = fact([(1, true), (2, true)])
        let pinned = after.conditions(pinning: effects)
        XCTAssertEqual(pinned.mask, effects.mask)
        XCTAssertEqual(pinned.get(1), false)
        XCTAssertEqual(pinned.get(2), true)
        XCTAssertNil(pinned.get(0))
    }

    func testRichPinningSetBecomesEquals() {
        // The pinned value comes from self, not from the effect's payload, and
        // facts outside the effects are not constrained.
        let before = ReferenceRichWorldState(["door": "closed", "alarm": false])
        let effects: [String: StateEffect] = ["door": .set("open")]
        XCTAssertEqual(before.conditions(pinning: effects), ["door": .equals("closed")])
        XCTAssertEqual(before.applying(effects).conditions(pinning: effects), ["door": .equals("open")])
    }

    func testRichPinningAddBecomesLowerBound() {
        // Ammo 5 with an "add 2" effect: the state after has 7, so the pinned
        // condition is "ammo is at least 7" — more than declared still counts.
        let start = ReferenceRichWorldState(["ammo": 5])
        let effects: [String: StateEffect] = ["ammo": .add(2)]
        let pinned = start.applying(effects).conditions(pinning: effects)
        XCTAssertEqual(pinned, ["ammo": .greaterThanOrEqual(7)])
    }

    func testRichPinningSubtractBecomesUpperBound() {
        let start = ReferenceRichWorldState(["weight": 10])
        let effects: [String: StateEffect] = ["weight": .subtract(4)]
        let pinned = start.applying(effects).conditions(pinning: effects)
        XCTAssertEqual(pinned, ["weight": .lessThanOrEqual(6)])
    }

    func testRichPinningNegativeDeltaFollowsDirectionOfChange() {
        let start = ReferenceRichWorldState(["heat": 10])
        let cooling: [String: StateEffect] = ["heat": .add(-3)]
        XCTAssertEqual(
            start.applying(cooling).conditions(pinning: cooling),
            ["heat": .lessThanOrEqual(7)]
        )
        let warming: [String: StateEffect] = ["heat": .subtract(-3)]
        XCTAssertEqual(
            start.applying(warming).conditions(pinning: warming),
            ["heat": .greaterThanOrEqual(13)]
        )
    }

    // MARK: - Sub-planner goals

    func testDefaultSubGoalIsPinnedEffects() {
        let goal = engage().subGoal(from: allClear)
        XCTAssertEqual(goal.mask, fact([(2, true)]).mask)
        XCTAssertEqual(goal.get(2), true)
    }

    func testCustomSubGoalOverridesDefault() {
        let careful = GOAPSubPlanner<Prim>(
            name: "engageAndRelease",
            preconditions: BooleanWorldState(),
            effects: fact([(2, true)]),
            children: [.primitive(pickup), .primitive(load), .primitive(shoot)],
            subGoal: { _ in BooleanWorldState.facts([(2, true), (1, false)]) }
        )
        let goal = careful.subGoal(from: allClear)
        XCTAssertEqual(goal.get(1), false)
        XCTAssertEqual(goal.get(2), true)
    }

    // MARK: - refine

    func testRefineFromEmptyHanded() {
        let plan = planner.refine(engage(), from: fact([(0, false), (1, false), (2, false), (3, true)]))
        XCTAssertEqual(plan?.actions.map(\.name), ["pickupGun", "loadGun", "shootEnemy"])
    }

    func testRefineFromLoadedGunOnlyShoots() {
        let plan = planner.refine(engage(), from: fact([(0, true), (1, true), (2, false), (3, true)]))
        XCTAssertEqual(plan?.actions.map(\.name), ["shootEnemy"])
    }

    func testRefineReturnsNilWhenChildrenFallShort() {
        let plan = planner.refine(
            engage(children: [.primitive(pickup), .primitive(load)]),
            from: allClear
        )
        XCTAssertNil(plan)
    }

    func testRefineRelativeEffectIsRelativeToStart() {
        let restock = GOAPSubPlanner<BasicAction<ReferenceRichWorldState>>(
            name: "restock",
            preconditions: [:],
            effects: ["ammo": .add(2)],
            children: [.primitive(BasicAction(
                name: "loadMagazine",
                preconditions: [:],
                effects: ["ammo": .add(1)]
            ))]
        )
        let richPlanner = GOAPPlanner<ReferenceRichWorldState>()
        XCTAssertEqual(
            richPlanner.refine(restock, from: ReferenceRichWorldState(["ammo": 5]))?.states.last,
            ReferenceRichWorldState(["ammo": 7])
        )
        XCTAssertEqual(
            richPlanner.refine(restock, from: ReferenceRichWorldState(["ammo": 1]))?.actions.count,
            2
        )
    }

    // MARK: - planHierarchically

    func testAgentScenarioStructure() throws {
        let plan = try solve(agentTasks()).get()

        XCTAssertEqual(shape(plan), ["p:takeCover", "s:engage", "p:radioIn"])
        XCTAssertEqual(plan.states.count, plan.steps.count + 1)
        XCTAssertEqual(plan.states.first, allClear)
        XCTAssertTrue(plan.states.last!.satisfies(fact([(4, true)])))

        guard case .subPlan(_, let inner) = plan.steps[1] else { return XCTFail("expected a sub-plan") }
        XCTAssertEqual(shape(inner), ["p:pickupGun", "p:loadGun", "p:shootEnemy"])
        XCTAssertEqual(inner.states.count, inner.steps.count + 1)
        XCTAssertEqual(plan.states[2], inner.states.last)
    }

    func testFlattenedOrderAndTrajectory() throws {
        let flat = try solve(agentTasks()).get().flattened

        XCTAssertEqual(
            flat.actions.map(\.name),
            ["takeCover", "pickupGun", "loadGun", "shootEnemy", "radioIn"]
        )
        XCTAssertEqual(flat.states.count, flat.actions.count + 1)
        for i in 0..<flat.actions.count {
            XCTAssertEqual(flat.states[i + 1], flat.states[i].applying(flat.actions[i].effects))
        }
    }

    func testNestedSubPlanners() throws {
        // assault → approach, engage (itself a sub-planner), seize
        let approach = Prim(
            name: "approach",
            preconditions: fact([(3, false)]),
            effects: fact([(3, true)])
        )
        let seize = Prim(
            name: "seize",
            preconditions: fact([(2, true)]),
            effects: fact([(4, true)])
        )
        let assault = GOAPSubPlanner<Prim>(
            name: "assault",
            cost: 9,
            preconditions: BooleanWorldState(),
            effects: fact([(4, true)]),
            children: [.primitive(approach), .subPlanner(engage()), .primitive(seize)]
        )
        let plan = try solve([.subPlanner(assault)]).get()

        XCTAssertEqual(shape(plan), ["s:assault"])
        guard case .subPlan(_, let level1) = plan.steps[0] else { return XCTFail("expected a sub-plan") }
        XCTAssertEqual(shape(level1), ["p:approach", "s:engage", "p:seize"])
        guard case .subPlan(_, let level2) = level1.steps[1] else { return XCTFail("expected a sub-plan") }
        XCTAssertEqual(shape(level2), ["p:pickupGun", "p:loadGun", "p:shootEnemy"])
        XCTAssertEqual(
            plan.flattened.actions.map(\.name),
            ["approach", "pickupGun", "loadGun", "shootEnemy", "seize"]
        )
    }

    func testFlattenedTotalCostSumsPrimitiveCosts() throws {
        // takeCover 1 + pickup 1 + load 1 + shoot 1 + radio 1 = 5, whereas the
        // declared cost of "engage" is 10 (the level would sum to 12).
        let tasks: [GOAPTask<Prim>] = [.primitive(takeCover), .subPlanner(engage(cost: 10)), .primitive(radioIn)]
        let plan = try solve(tasks).get()
        XCTAssertEqual(plan.flattened.totalCost, 5)
    }

    func testFlattenedTotalCostUsesDynamicPrimitiveCost() throws {
        // Walking is cheap in cover and expensive in the open.
        struct Walk: GOAPAction {
            let name = "walk"
            let cost = 1
            let preconditions = BooleanWorldState.facts([(4, false)])
            let effects = BooleanWorldState.facts([(4, true)])
            func cost(in state: BooleanWorldState) -> Int { state.get(3) == true ? 2 : 7 }
        }
        let tasks: [GOAPTask<Walk>] = [.primitive(Walk())]
        let result = planner.planHierarchically(
            from: allClear,
            goal: BooleanWorldState.facts([(4, true)]),
            tasks: tasks
        )
        XCTAssertEqual(try result.get().flattened.totalCost, 7)
    }

    func testGoalAlreadySatisfiedYieldsEmptyPlan() throws {
        let start = fact([(0, false), (1, false), (2, false), (3, false), (4, true)])
        let plan = try solve(agentTasks(), from: start).get()
        XCTAssertTrue(plan.steps.isEmpty)
        XCTAssertEqual(plan.states, [start])
        XCTAssertTrue(plan.flattened.isEmpty)
    }

    func testDeterministicAcrossRepeatedCalls() throws {
        let expected = try solve(agentTasks()).get().flattened.actions.map(\.name)
        for _ in 0..<20 {
            XCTAssertEqual(try solve(agentTasks()).get().flattened.actions.map(\.name), expected)
        }
    }

    // MARK: - Default sub-goal with numeric facts

    private typealias RichPrim = BasicAction<ReferenceRichWorldState>
    private let richPlanner = GOAPPlanner<ReferenceRichWorldState>()

    func testRefineAcceptsOvershootingARelativeEffect() {
        // "heal" promises +30; bandages come in steps of 20. Two of them give
        // +40, which delivers the promise even though it never equals +30.
        let heal = GOAPSubPlanner<RichPrim>(
            name: "heal",
            preconditions: [:],
            effects: ["health": .add(30)],
            children: [.primitive(RichPrim(name: "bandage", preconditions: [:], effects: ["health": .add(20)]))]
        )
        let plan = richPlanner.refine(heal, from: ReferenceRichWorldState(["health": 10]))
        XCTAssertEqual(plan?.actions.map(\.name), ["bandage", "bandage"])
        XCTAssertEqual(plan?.states.last, ReferenceRichWorldState(["health": 50]))
    }

    func testRefineTreatsSubtractAsAnUpperBound() {
        // "lighten" promises -5; each drop sheds 3, so two drops overshoot to -6.
        let lighten = GOAPSubPlanner<RichPrim>(
            name: "lighten",
            preconditions: [:],
            effects: ["load": .subtract(5)],
            children: [.primitive(RichPrim(name: "drop", preconditions: [:], effects: ["load": .subtract(3)]))]
        )
        let plan = richPlanner.refine(lighten, from: ReferenceRichWorldState(["load": 20]))
        XCTAssertEqual(plan?.states.last, ReferenceRichWorldState(["load": 14]))
    }

    func testRefineMatchesSetGoalAcrossIntegerAndReal() {
        // The composite declares a real 6.0; the child counts an integer up to 6.
        let fill = GOAPSubPlanner<RichPrim>(
            name: "fill",
            preconditions: [:],
            effects: ["fuel": .set(6.0)],
            children: [.primitive(RichPrim(name: "pump", preconditions: [:], effects: ["fuel": .add(1)]))]
        )
        let plan = richPlanner.refine(fill, from: ReferenceRichWorldState(["fuel": 5]))
        XCTAssertEqual(plan?.actions.map(\.name), ["pump"])
    }

    func testRefineToleratesFloatingPointDriftOnRelativeEffect() {
        // 0.1 three times is 0.30000000000000004, not 0.3.
        let fill = GOAPSubPlanner<RichPrim>(
            name: "fill",
            preconditions: [:],
            effects: ["level": .add(0.3)],
            children: [.primitive(RichPrim(name: "drip", preconditions: [:], effects: ["level": .add(0.1)]))]
        )
        let plan = richPlanner.refine(fill, from: ReferenceRichWorldState(["level": 0.0]))
        XCTAssertEqual(plan?.count, 3)
    }

    func testRichHierarchyPlansEndToEnd() throws {
        let buyAxe = RichPrim(
            name: "buyAxe",
            cost: 2,
            preconditions: ["hasAxe": .equals(false)],
            effects: ["hasAxe": .set(true)]
        )
        let chop = RichPrim(name: "chop", preconditions: ["hasAxe": .equals(true)], effects: ["wood": .add(1)])
        let gather = GOAPSubPlanner<RichPrim>(
            name: "gather",
            cost: 4,
            preconditions: [:],
            effects: ["wood": .add(3)],
            children: [.primitive(buyAxe), .primitive(chop)]
        )
        let build = RichPrim(
            name: "build",
            preconditions: ["wood": .greaterThanOrEqual(3)],
            effects: ["wood": .subtract(3), "hut": .set(true)]
        )
        let start = ReferenceRichWorldState(["hasAxe": false, "wood": 0, "hut": false])
        let plan = try richPlanner.planHierarchically(
            from: start,
            goal: ["hut": .equals(true)],
            tasks: [.subPlanner(gather), .primitive(build)]
        ).get()
        XCTAssertEqual(plan.flattened.actions.map(\.name), ["buyAxe", "chop", "chop", "chop", "build"])
        XCTAssertEqual(plan.states.last, ReferenceRichWorldState(["hasAxe": true, "wood": 0, "hut": true]))
    }

    // MARK: - States and composites outside the built-in types

    /// A `WorldState` with only the three planning requirements — it does not
    /// adopt `PinnableWorldState`.
    private struct Counter: WorldState {
        var value: Int
        func satisfies(_ minimum: Int) -> Bool { value >= minimum }
        func applying(_ delta: Int) -> Counter { Counter(value: value + delta) }
        func heuristicDistance(to minimum: Int) -> Int { value >= minimum ? 0 : 1 }
    }

    func testPlainWorldStateWorksWithExplicitSubGoal() throws {
        typealias Step = BasicAction<Counter>
        let climb = GOAPSubPlanner<Step>(
            name: "climb",
            preconditions: 0,
            effects: 5,
            children: [.primitive(Step(name: "step", preconditions: 0, effects: 2))],
            subGoal: { $0.value + 5 }
        )
        let plan = try GOAPPlanner<Counter>().planHierarchically(
            from: Counter(value: 0),
            goal: 5,
            tasks: [.subPlanner(climb)]
        ).get()
        XCTAssertEqual(plan.flattened.actions.map(\.name), ["step", "step", "step"])
        XCTAssertEqual(plan.states.last, Counter(value: 6))
    }

    /// A hand-written composite that relies on the protocol's default
    /// `subGoal(from:)`.
    private struct Engage: GOAPCompositeAction {
        let name = "engage"
        let cost = 3
        let preconditions = BooleanWorldState()
        let effects = BooleanWorldState.facts([(2, true)])
        let children: [Prim]
        func subActions(in state: BooleanWorldState) -> [Prim] { children }
    }

    func testCustomCompositeGetsPinnedEffectsAsDefaultSubGoal() {
        let composite = Engage(children: [pickup, load, shoot])
        XCTAssertEqual(composite.subGoal(from: allClear), fact([(2, true)]))
        XCTAssertEqual(
            planner.refine(composite, from: allClear)?.actions.map(\.name),
            ["pickupGun", "loadGun", "shootEnemy"]
        )
    }

    // MARK: - Errors

    func testNoPlanAtTopLevel() {
        let result = solve([.primitive(takeCover)])
        XCTAssertEqual(result.failure, .noPlan)
    }

    func testRefinementFailedNamesSubPlannerAndDepth() {
        // The children can arm the gun but never fire it.
        let tasks: [GOAPTask<Prim>] = [
            .primitive(takeCover),
            .subPlanner(engage(children: [.primitive(pickup), .primitive(load)])),
            .primitive(radioIn),
        ]
        XCTAssertEqual(solve(tasks).failure, .refinementFailed(subPlanner: "engage", depth: 1))
    }

    func testRefinementFailedAtDepthTwo() {
        // outer → takeCover, engage (children fall short), radioIn
        let outer = GOAPSubPlanner<Prim>(
            name: "outer",
            preconditions: BooleanWorldState(),
            effects: fact([(4, true)]),
            children: [
                .primitive(takeCover),
                .subPlanner(engage(children: [.primitive(pickup), .primitive(load)])),
                .primitive(radioIn),
            ]
        )
        XCTAssertEqual(
            solve([.subPlanner(outer)]).failure,
            .refinementFailed(subPlanner: "engage", depth: 2)
        )
    }

    func testInconsistentAtNestedLevel() {
        let outer = GOAPSubPlanner<Prim>(
            name: "outer",
            preconditions: BooleanWorldState(),
            effects: fact([(4, true)]),
            children: [.primitive(takeCover), .subPlanner(engage()), .primitive(sneakPast)]
        )
        XCTAssertEqual(
            solve([.subPlanner(outer)]).failure,
            .inconsistent(after: "engage", depth: 1)
        )
    }

    func testMaxDepthZeroAllowsPrimitiveOnlyPlan() throws {
        // radioIn needs the enemy dead, so shooting comes first.
        let tasks: [GOAPTask<Prim>] = [
            .primitive(pickup), .primitive(load), .primitive(shoot), .primitive(radioIn),
        ]
        let plan = try solve(tasks, maxDepth: 0).get()
        XCTAssertEqual(plan.flattened.actions.map(\.name), ["pickupGun", "loadGun", "shootEnemy", "radioIn"])
    }

    // "sneakPast" needs empty hands, but engage's children pick the gun up
    // even though its declared effects never mention it.
    private let sneakPast = Prim(
        name: "sneakPast",
        preconditions: BooleanWorldState.facts([(0, false), (2, true)]),
        effects: BooleanWorldState.facts([(4, true)])
    )

    func testInconsistentWhenChildrenBreakNextPrecondition() {
        let tasks: [GOAPTask<Prim>] = [
            .primitive(takeCover), .subPlanner(engage()), .primitive(sneakPast),
        ]
        XCTAssertEqual(solve(tasks).failure, .inconsistent(after: "engage", depth: 0))
    }

    func testInconsistentWhenLevelGoalIsMissed() {
        // The level's goal wants empty hands, which engage's declared effects
        // leave alone but its children give up by picking the gun up.
        let goal = fact([(2, true), (0, false)])
        let tasks: [GOAPTask<Prim>] = [.primitive(takeCover), .subPlanner(engage())]
        XCTAssertEqual(solve(tasks, goal: goal).failure, .inconsistent(after: "engage", depth: 0))
    }

    func testDepthExceededWhenNoExpansionAllowed() {
        XCTAssertEqual(
            solve(agentTasks(), maxDepth: 0).failure,
            .depthExceeded(subPlanner: "engage", depth: 1)
        )
    }

    func testDepthExceededForChainDeeperThanMaxDepth() {
        let inner = GOAPSubPlanner<Prim>(
            name: "inner",
            preconditions: BooleanWorldState(),
            effects: fact([(4, true)]),
            children: [.primitive(radioInForced)]
        )
        let middle = GOAPSubPlanner<Prim>(
            name: "middle",
            preconditions: BooleanWorldState(),
            effects: fact([(4, true)]),
            children: [.subPlanner(inner)]
        )
        let outer = GOAPSubPlanner<Prim>(
            name: "outer",
            preconditions: BooleanWorldState(),
            effects: fact([(4, true)]),
            children: [.subPlanner(middle)]
        )
        XCTAssertNotNil(try? solve([.subPlanner(outer)], maxDepth: 3).get())
        XCTAssertEqual(
            solve([.subPlanner(outer)], maxDepth: 1).failure,
            .depthExceeded(subPlanner: "middle", depth: 2)
        )
        // The depth reported is the level the refused sub-plan would have
        // been at: always one past the limit.
        XCTAssertEqual(
            solve([.subPlanner(outer)], maxDepth: 2).failure,
            .depthExceeded(subPlanner: "inner", depth: 3)
        )
    }

    private let radioInForced = Prim(
        name: "radioInForced",
        preconditions: BooleanWorldState(),
        effects: BooleanWorldState.facts([(4, true)])
    )
}

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
