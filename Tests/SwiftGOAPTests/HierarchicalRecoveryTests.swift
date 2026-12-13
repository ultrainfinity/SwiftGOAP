import XCTest
@testable import SwiftGOAP

/// Hierarchical planning beyond the single-pass happy path: failure
/// attribution, search limits, recovery, costs, custom composites, dynamic
/// task sets and multiple goals.
final class HierarchicalRecoveryTests: XCTestCase {

    typealias Prim = BasicAction<BooleanWorldState>
    typealias Outcome = Result<GOAPHierarchicalPlan<Prim>, GOAPHierarchyError>

    // Facts: 0=hasGun, 1=gunLoaded, 2=enemyDead, 3=atCover, 4=reported
    private func fact(_ pairs: [(Int, Bool)]) -> BooleanWorldState {
        BooleanWorldState.facts(pairs)
    }

    private func prim(_ name: String, cost: Int = 1, needs: [(Int, Bool)] = [], gives: [(Int, Bool)]) -> Prim {
        Prim(name: name, cost: cost, preconditions: fact(needs), effects: fact(gives))
    }

    private var pickup: Prim { prim("pickupGun", needs: [(0, false)], gives: [(0, true)]) }
    private var load: Prim { prim("loadGun", needs: [(0, true), (1, false)], gives: [(1, true)]) }
    private var shoot: Prim { prim("shootEnemy", needs: [(0, true), (1, true)], gives: [(1, false), (2, true)]) }
    private var takeCover: Prim { prim("takeCover", needs: [(3, false)], gives: [(3, true)]) }
    private var radioIn: Prim { prim("radioIn", needs: [(2, true)], gives: [(4, true)]) }
    private var dropGun: Prim { prim("dropGun", needs: [(0, true)], gives: [(0, false)]) }
    private var sneakPast: Prim { prim("sneakPast", needs: [(0, false), (2, true)], gives: [(4, true)]) }
    private var snipe: Prim { prim("snipe", cost: 2, gives: [(2, true)]) }

    private func engage(
        cost: Int = 3,
        needs: [(Int, Bool)] = [(3, true)],
        children: [GOAPTask<Prim>]? = nil
    ) -> GOAPSubPlanner<Prim> {
        GOAPSubPlanner(
            name: "engage",
            cost: cost,
            preconditions: fact(needs),
            effects: fact([(2, true)]),
            children: children ?? [.primitive(pickup), .primitive(load), .primitive(shoot)]
        )
    }

    /// A sub-planner that promises a dead enemy over the given children.
    private func attack(_ name: String, cost: Int, children: [GOAPTask<Prim>]) -> GOAPSubPlanner<Prim> {
        GOAPSubPlanner(
            name: name,
            cost: cost,
            preconditions: BooleanWorldState(),
            effects: fact([(2, true)]),
            children: children
        )
    }

    private var allClear: BooleanWorldState {
        fact([(0, false), (1, false), (2, false), (3, false), (4, false)])
    }
    private var enemyDead: BooleanWorldState { fact([(2, true)]) }
    private var reported: BooleanWorldState { fact([(4, true)]) }

    private let planner = GOAPPlanner<BooleanWorldState>()

    private func names(_ result: Outcome) -> [String]? {
        (try? result.get())?.flattened.actions.map(\.name)
    }

    private func assertTrajectoryIsConsistent(
        _ plan: GOAPPlan<Prim>,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(plan.states.count, plan.actions.count + 1, file: file, line: line)
        for i in 0..<plan.actions.count {
            XCTAssertTrue(plan.states[i].satisfies(plan.actions[i].preconditions), file: file, line: line)
            XCTAssertEqual(plan.states[i + 1], plan.states[i].applying(plan.actions[i].effects), file: file, line: line)
        }
    }

    // MARK: - Failure attribution

    func testInconsistentNamesTheExpansionThatBrokeTheLevel() {
        // Facts here: 0=hasGun, 1=aDone, 2=bDone, 3=final.
        // "A" picks a gun up without declaring it; "B" is harmless; "p" needs
        // empty hands. The step that fails comes right after B, but A is at fault.
        let a = GOAPSubPlanner<Prim>(
            name: "A",
            preconditions: fact([(1, false)]),
            effects: fact([(1, true)]),
            children: [.primitive(prim("grab", gives: [(0, true), (1, true)]))]
        )
        let b = GOAPSubPlanner<Prim>(
            name: "B",
            preconditions: fact([(1, true)]),
            effects: fact([(2, true)]),
            children: [.primitive(prim("mark", gives: [(2, true)]))]
        )
        let p = prim("p", needs: [(0, false), (2, true)], gives: [(3, true)])
        let result = planner.planHierarchically(
            from: fact([(0, false), (1, false), (2, false), (3, false)]),
            goal: fact([(3, true)]),
            tasks: [.subPlanner(a), .subPlanner(b), .primitive(p)]
        )
        XCTAssertEqual(result.failure, .inconsistent(after: "A", depth: 0))
    }

    func testEmptyExpansionThatDeliversNothingIsInconsistent() {
        // The custom sub-goal already holds, so the sub-plan is empty and the
        // declared effect never happens.
        let idle = GOAPSubPlanner<Prim>(
            name: "idle",
            preconditions: BooleanWorldState(),
            effects: fact([(2, true)]),
            children: [.primitive(shoot)],
            subGoal: { _ in BooleanWorldState() }
        )
        let result = planner.planHierarchically(
            from: allClear,
            goal: reported,
            tasks: [.subPlanner(idle), .primitive(radioIn)]
        )
        XCTAssertEqual(result.failure, .inconsistent(after: "idle", depth: 0))
    }

    // MARK: - Search limits

    func testNodeLimitAtSubLevelIsNotReportedAsUnreachable() {
        // The top level needs one expansion, the sub-level three.
        let tight = GOAPPlanner<BooleanWorldState>(maxNodes: 2)
        let tasks: [GOAPTask<Prim>] = [.subPlanner(engage(needs: []))]
        XCTAssertEqual(
            tight.planHierarchically(from: allClear, goal: enemyDead, tasks: tasks).failure,
            .nodeLimitReached(subPlanner: "engage", depth: 1)
        )
        XCTAssertNotNil(names(planner.planHierarchically(from: allClear, goal: enemyDead, tasks: tasks)))
    }

    func testNodeLimitAtTopLevel() {
        let tight = GOAPPlanner<BooleanWorldState>(maxNodes: 1)
        let tasks: [GOAPTask<Prim>] = [.primitive(pickup), .primitive(load), .primitive(shoot)]
        XCTAssertEqual(
            tight.planHierarchically(from: allClear, goal: enemyDead, tasks: tasks).failure,
            .nodeLimitReached(subPlanner: nil, depth: 0)
        )
        // The flat planner still answers with a plain nil.
        XCTAssertNil(tight.plan(from: allClear, goal: enemyDead, actions: [pickup, load, shoot]))
    }

    // MARK: - refine

    func testRefineReturnsNilWhenCompositePreconditionsDoNotHold() {
        // engage needs cover; allClear has none.
        XCTAssertNil(planner.refine(engage(), from: allClear))
        XCTAssertNotNil(planner.refine(engage(), from: allClear.applying(takeCover.effects)))
    }

    func testLazyExecutionDescendsThroughNestedSubPlanners() throws {
        let seize = prim("seize", needs: [(2, true)], gives: [(4, true)])
        let assault = GOAPSubPlanner<Prim>(
            name: "assault",
            cost: 9,
            preconditions: BooleanWorldState(),
            effects: reported,
            children: [.primitive(takeCover), .subPlanner(engage()), .primitive(seize)]
        )
        // refine hands back the nested sub-planner as a step of its own.
        let level = try XCTUnwrap(planner.refine(assault, from: allClear))
        XCTAssertEqual(level.actions.map(\.name), ["takeCover", "engage", "seize"])

        // Executing lazily means refining each composite when it is reached.
        var state = allClear
        var executed: [String] = []
        func run(_ task: GOAPTask<Prim>) -> Bool {
            switch task {
            case .primitive(let action):
                guard state.satisfies(action.preconditions) else { return false }
                executed.append(action.name)
                state = state.applying(action.effects)
                return true
            case .subPlanner(let composite):
                guard let subPlan = planner.refine(composite, from: state) else { return false }
                for step in subPlan.actions where !run(step) { return false }
                return true
            }
        }
        XCTAssertTrue(run(.subPlanner(assault)))
        XCTAssertEqual(executed, ["takeCover", "pickupGun", "loadGun", "shootEnemy", "seize"])

        // Same primitives, same final state as expanding everything up front.
        let eager = try planner.planHierarchically(
            from: allClear, goal: reported, tasks: [.subPlanner(assault)]
        ).get()
        XCTAssertEqual(eager.flattened.actions.map(\.name), executed)
        XCTAssertEqual(eager.states.last, state)
    }

    // MARK: - Recovery

    func testRecoveryRoutesAroundSubPlannerThatCannotExpand() throws {
        // The rifle looks cheaper but its children never fire.
        let rifle = attack("engageRifle", cost: 2, children: [.primitive(pickup)])
        let knife = attack("engageKnife", cost: 5, children: [.primitive(prim("stab", gives: [(2, true)]))])
        let tasks: [GOAPTask<Prim>] = [.subPlanner(rifle), .subPlanner(knife)]

        XCTAssertEqual(
            planner.planHierarchically(from: allClear, goal: enemyDead, tasks: tasks).failure,
            .refinementFailed(subPlanner: "engageRifle", depth: 1)
        )
        let recovered = try planner.planHierarchically(
            from: allClear, goal: enemyDead, tasks: tasks, recovery: .replan(maxAttempts: 1)
        ).get()
        XCTAssertEqual(recovered.flattened.actions.map(\.name), ["stab"])
        guard case .subPlan(let chosen, _) = recovered.steps[0] else { return XCTFail("expected a sub-plan") }
        XCTAssertEqual(chosen.name, "engageKnife")
    }

    func testRecoveryReplansRestOfLevelAfterUndeclaredSideEffect() throws {
        // engage leaves the agent holding a gun; sneakPast needs empty hands.
        let tasks: [GOAPTask<Prim>] = [
            .primitive(takeCover), .subPlanner(engage()), .primitive(sneakPast), .primitive(dropGun),
        ]
        XCTAssertEqual(
            planner.planHierarchically(from: allClear, goal: reported, tasks: tasks).failure,
            .inconsistent(after: "engage", depth: 0)
        )
        let recovered = try planner.planHierarchically(
            from: allClear, goal: reported, tasks: tasks, recovery: .replan(maxAttempts: 1)
        ).get()
        XCTAssertEqual(
            recovered.flattened.actions.map(\.name),
            ["takeCover", "pickupGun", "loadGun", "shootEnemy", "dropGun", "sneakPast"]
        )
        XCTAssertEqual(recovered.states.count, recovered.steps.count + 1)
        assertTrajectoryIsConsistent(recovered.flattened)
        XCTAssertTrue(recovered.states[recovered.states.count - 1].satisfies(reported))
    }

    func testRecoveryRepairsALevelThatMissesItsGoal() throws {
        // The goal wants the enemy dead and empty hands; engage's declaration
        // says nothing about hands, its children pick a gun up.
        let goal = fact([(2, true), (0, false)])
        let tasks: [GOAPTask<Prim>] = [.subPlanner(engage(needs: [])), .primitive(dropGun)]
        XCTAssertEqual(
            planner.planHierarchically(from: allClear, goal: goal, tasks: tasks).failure,
            .inconsistent(after: "engage", depth: 0)
        )
        let recovered = planner.planHierarchically(
            from: allClear, goal: goal, tasks: tasks, recovery: .replan(maxAttempts: 1)
        )
        XCTAssertEqual(names(recovered), ["pickupGun", "loadGun", "shootEnemy", "dropGun"])
    }

    func testRecoveryStopsWhenAttemptsRunOut() {
        let first = attack("first", cost: 1, children: [.primitive(pickup)])
        let second = attack("second", cost: 2, children: [.primitive(takeCover)])
        let third = attack("third", cost: 3, children: [.primitive(snipe)])
        let tasks: [GOAPTask<Prim>] = [.subPlanner(first), .subPlanner(second), .subPlanner(third)]

        XCTAssertEqual(
            planner.planHierarchically(
                from: allClear, goal: enemyDead, tasks: tasks, recovery: .replan(maxAttempts: 1)
            ).failure,
            .refinementFailed(subPlanner: "second", depth: 1)
        )
        XCTAssertEqual(
            names(planner.planHierarchically(
                from: allClear, goal: enemyDead, tasks: tasks, recovery: .replan(maxAttempts: 2)
            )),
            ["snipe"]
        )
    }

    func testRecoveryWithZeroAttemptsBehavesLikeNone() {
        let rifle = attack("engageRifle", cost: 2, children: [.primitive(pickup)])
        let knife = attack("engageKnife", cost: 5, children: [.primitive(snipe)])
        let tasks: [GOAPTask<Prim>] = [.subPlanner(rifle), .subPlanner(knife)]
        XCTAssertEqual(
            planner.planHierarchically(
                from: allClear, goal: enemyDead, tasks: tasks, recovery: .replan(maxAttempts: 0)
            ).failure,
            .refinementFailed(subPlanner: "engageRifle", depth: 1)
        )
    }

    func testRecoveryReportsTheFailureWhenNoOtherRouteExists() {
        let rifle = attack("engageRifle", cost: 2, children: [.primitive(pickup)])
        XCTAssertEqual(
            planner.planHierarchically(
                from: allClear, goal: enemyDead, tasks: [.subPlanner(rifle)], recovery: .replan(maxAttempts: 5)
            ).failure,
            .refinementFailed(subPlanner: "engageRifle", depth: 1)
        )
    }

    func testRecoveryAppliesInsideNestedLevels() {
        let rifle = attack("engageRifle", cost: 2, children: [.primitive(pickup)])
        let knife = attack("engageKnife", cost: 5, children: [.primitive(prim("stab", gives: [(2, true)]))])
        let outer = attack("outer", cost: 1, children: [.subPlanner(rifle), .subPlanner(knife)])

        XCTAssertEqual(
            planner.planHierarchically(from: allClear, goal: enemyDead, tasks: [.subPlanner(outer)]).failure,
            .refinementFailed(subPlanner: "engageRifle", depth: 2)
        )
        XCTAssertEqual(
            names(planner.planHierarchically(
                from: allClear, goal: enemyDead, tasks: [.subPlanner(outer)], recovery: .replan(maxAttempts: 1)
            )),
            ["stab"]
        )
    }

    func testRecoveryRoutesAroundDepthLimit() {
        // The only composite is too deep to expand; a primitive route exists.
        let tasks: [GOAPTask<Prim>] = [.subPlanner(attack("deep", cost: 1, children: [.primitive(snipe)])), .primitive(snipe)]
        XCTAssertEqual(
            planner.planHierarchically(from: allClear, goal: enemyDead, tasks: tasks, maxDepth: 0).failure,
            .depthExceeded(subPlanner: "deep", depth: 1)
        )
        XCTAssertEqual(
            names(planner.planHierarchically(
                from: allClear, goal: enemyDead, tasks: tasks, maxDepth: 0, recovery: .replan(maxAttempts: 1)
            )),
            ["snipe"]
        )
    }

    func testRecoveryIsDeterministic() {
        let tasks: [GOAPTask<Prim>] = [
            .primitive(takeCover), .subPlanner(engage()), .primitive(sneakPast), .primitive(dropGun),
        ]
        let expected = names(planner.planHierarchically(
            from: allClear, goal: reported, tasks: tasks, recovery: .replan(maxAttempts: 2)
        ))
        XCTAssertNotNil(expected)
        for _ in 0..<20 {
            XCTAssertEqual(
                names(planner.planHierarchically(
                    from: allClear, goal: reported, tasks: tasks, recovery: .replan(maxAttempts: 2)
                )),
                expected
            )
        }
    }

    // MARK: - Cost

    func testDynamicCostSteersTheLevel() {
        // Engaging is cheap with a gun in hand and expensive without one.
        let engageByState = GOAPSubPlanner<Prim>(
            name: "engage",
            cost: 4,
            dynamicCost: { $0.get(0) == true ? 1 : 10 },
            preconditions: BooleanWorldState(),
            effects: fact([(2, true)]),
            children: [.primitive(pickup), .primitive(load), .primitive(shoot)]
        )
        let armed = allClear.applying(pickup.effects)
        XCTAssertEqual(engageByState.cost(in: allClear), 10)
        XCTAssertEqual(engageByState.cost(in: armed), 1)
        XCTAssertEqual(GOAPTask.subPlanner(engageByState).cost(in: armed), 1)
        XCTAssertEqual(engage(cost: 4).cost(in: armed), 4)

        let tasks: [GOAPTask<Prim>] = [.subPlanner(engageByState), .primitive(snipe)]
        XCTAssertEqual(names(planner.planHierarchically(from: allClear, goal: enemyDead, tasks: tasks)), ["snipe"])
        XCTAssertEqual(
            names(planner.planHierarchically(from: armed, goal: enemyDead, tasks: tasks)),
            ["loadGun", "shootEnemy"]
        )
    }

    func testExpandedCostComparesWhatSubPlansReallyCost() {
        // Declared at 1, engage beats the sniper shot (2) — and then costs 3.
        let cheapLooking = attack(
            "engage", cost: 1, children: [.primitive(pickup), .primitive(load), .primitive(shoot)]
        )
        let declared = planner.planHierarchically(
            from: allClear, goal: enemyDead, tasks: [.subPlanner(cheapLooking), .primitive(snipe)]
        )
        XCTAssertEqual((try? declared.get())?.flattened.totalCost, 3)

        let honest = cheapLooking.withExpandedCost(using: planner)
        XCTAssertEqual(honest.cost(in: allClear), 3)
        XCTAssertEqual(honest.cost(in: fact([(0, true), (1, true), (2, false)])), 1)
        let expanded = planner.planHierarchically(
            from: allClear, goal: enemyDead, tasks: [.subPlanner(honest), .primitive(snipe)]
        )
        XCTAssertEqual(names(expanded), ["snipe"])
        XCTAssertEqual((try? expanded.get())?.flattened.totalCost, 2)
    }

    func testExpandedCostFallsBackWhereTheSubPlannerCannotExpand() {
        let stuck = attack("stuck", cost: 7, children: [.primitive(pickup)])
        XCTAssertEqual(stuck.withExpandedCost(using: planner).cost(in: allClear), 7)
    }

    // MARK: - Composites and task sets outside the ready-made shapes

    /// A hand-written composite over primitives, with a state-dependent cost.
    private struct Engage: GOAPCompositeAction {
        let name = "engage"
        let cost = 3
        let preconditions = BooleanWorldState.facts([(3, true)])
        let effects = BooleanWorldState.facts([(2, true)])
        let children: [Prim]
        func subActions(in state: BooleanWorldState) -> [Prim] { children }
        func cost(in state: BooleanWorldState) -> Int { state.get(1) == true ? 1 : 3 }
    }

    func testCustomCompositeJoinsPlanHierarchicallyWhenWrapped() throws {
        let wrapped = GOAPSubPlanner<Prim>(Engage(children: [pickup, load, shoot]))
        XCTAssertEqual(wrapped.name, "engage")
        XCTAssertEqual(wrapped.cost, 3)
        XCTAssertEqual(wrapped.cost(in: fact([(1, true)])), 1)
        XCTAssertEqual(wrapped.subGoal(from: allClear), enemyDead)

        let plan = try planner.planHierarchically(
            from: allClear,
            goal: reported,
            tasks: [.primitive(takeCover), .subPlanner(wrapped), .primitive(radioIn)]
        ).get()
        XCTAssertEqual(
            plan.flattened.actions.map(\.name),
            ["takeCover", "pickupGun", "loadGun", "shootEnemy", "radioIn"]
        )
    }

    /// A hand-written composite whose sub-actions are tasks, so it can nest.
    private struct Assault: GOAPCompositeAction {
        let name = "assault"
        let cost = 9
        let preconditions = BooleanWorldState()
        let effects = BooleanWorldState.facts([(4, true)])
        let tasks: [GOAPTask<Prim>]
        func subActions(in state: BooleanWorldState) -> [GOAPTask<Prim>] { tasks }
    }

    func testCustomCompositeOverTasksNestsWhenWrapped() {
        let assault = Assault(tasks: [.primitive(takeCover), .subPlanner(engage()), .primitive(radioIn)])
        let wrapped = GOAPSubPlanner<Prim>(assault)
        XCTAssertEqual(
            names(planner.planHierarchically(from: allClear, goal: reported, tasks: [.subPlanner(wrapped)])),
            ["takeCover", "pickupGun", "loadGun", "shootEnemy", "radioIn"]
        )
    }

    func testChildrenCanBeGeneratedPerState() {
        // Before the gun is in hand the only thing on offer is picking it up.
        let pickup = self.pickup, load = self.load, shoot = self.shoot
        let staged = GOAPSubPlanner<Prim>(
            name: "engage",
            preconditions: BooleanWorldState(),
            effects: fact([(2, true)]),
            childrenFor: { state in
                state.get(0) == true ? [.primitive(load), .primitive(shoot)] : [.primitive(pickup)]
            }
        )
        XCTAssertEqual(staged.subActions(in: allClear).map(\.name), ["pickupGun"])
        XCTAssertEqual(
            names(planner.planHierarchically(from: allClear, goal: enemyDead, tasks: [.subPlanner(staged)])),
            ["pickupGun", "loadGun", "shootEnemy"]
        )
        XCTAssertEqual(
            planner.refine(staged, from: allClear)?.actions.map(\.name),
            ["pickupGun", "loadGun", "shootEnemy"]
        )
    }

    func testTopLevelTasksCanBeGeneratedPerState() {
        let takeCover = self.takeCover, radioIn = self.radioIn, engage = self.engage()
        let result: Outcome = planner.planHierarchically(
            from: allClear,
            goal: reported,
            tasksFor: { state in
                state.get(3) == true ? [.subPlanner(engage), .primitive(radioIn)] : [.primitive(takeCover)]
            }
        )
        XCTAssertEqual(names(result), ["takeCover", "pickupGun", "loadGun", "shootEnemy", "radioIn"])
    }

    func testCustomSubGoalIsUsedByPlanHierarchically() {
        // The sub-goal asks for more than the declared effect: empty hands too.
        let tidy = GOAPSubPlanner<Prim>(
            name: "engageAndDisarm",
            preconditions: BooleanWorldState(),
            effects: fact([(2, true)]),
            children: [.primitive(pickup), .primitive(load), .primitive(shoot), .primitive(dropGun)],
            subGoal: { _ in BooleanWorldState.facts([(2, true), (0, false)]) }
        )
        XCTAssertEqual(
            names(planner.planHierarchically(
                from: allClear, goal: reported, tasks: [.subPlanner(tidy), .primitive(sneakPast)]
            )),
            ["pickupGun", "loadGun", "shootEnemy", "dropGun", "sneakPast"]
        )
    }

    func testFlattenedSkipsAnEmptySubPlan() {
        let nothingToDo = GOAPHierarchicalPlan<Prim>(steps: [], states: [allClear])
        let after = allClear.applying(takeCover.effects)
        let plan = GOAPHierarchicalPlan<Prim>(
            steps: [.subPlan(engage(), nothingToDo), .primitive(takeCover)],
            states: [allClear, allClear, after]
        )
        XCTAssertEqual(plan.flattened.actions.map(\.name), ["takeCover"])
        XCTAssertEqual(plan.flattened.states, [allClear, after])
    }

    // MARK: - Multiple goals

    private func goalsScenario(engageChildren: [GOAPTask<Prim>]? = nil) -> [GOAPTask<Prim>] {
        [.primitive(takeCover), .subPlanner(engage(children: engageChildren)), .primitive(radioIn)]
    }

    func testMultiGoalPriorityPicksHighestAchievable() throws {
        let report = GOAPGoal<BooleanWorldState>(name: "report", conditions: reported, priority: 10)
        let hide = GOAPGoal<BooleanWorldState>(name: "hide", conditions: fact([(3, true)]), priority: 1)

        let chosen = try planner.planHierarchically(
            from: allClear, goals: [hide, report], tasks: goalsScenario()
        ).get()
        XCTAssertEqual(chosen.goal.name, "report")
        XCTAssertEqual(chosen.plan.flattened.count, 5)

        // With children that cannot fire, "report" fails to expand and the
        // next goal down is taken.
        let fallback = try planner.planHierarchically(
            from: allClear,
            goals: [hide, report],
            tasks: goalsScenario(engageChildren: [.primitive(pickup), .primitive(load)])
        ).get()
        XCTAssertEqual(fallback.goal.name, "hide")
        XCTAssertEqual(fallback.plan.flattened.actions.map(\.name), ["takeCover"])
    }

    func testMultiGoalMaxUtilityWeighsRealCost() throws {
        // report: 4 - 5 primitives = -1; hide: 1 - 1 = 0.
        let report = GOAPGoal<BooleanWorldState>(name: "report", conditions: reported, priority: 4)
        let hide = GOAPGoal<BooleanWorldState>(name: "hide", conditions: fact([(3, true)]), priority: 1)
        let byUtility = try planner.planHierarchically(
            from: allClear, goals: [report, hide], tasks: goalsScenario(), selectingBy: .maxUtility
        ).get()
        XCTAssertEqual(byUtility.goal.name, "hide")
        let byPriority = try planner.planHierarchically(
            from: allClear, goals: [report, hide], tasks: goalsScenario(), selectingBy: .priority
        ).get()
        XCTAssertEqual(byPriority.goal.name, "report")
    }

    func testMultiGoalReportsFailureOfHighestPriorityGoal() {
        let report = GOAPGoal<BooleanWorldState>(name: "report", conditions: reported, priority: 10)
        let fly = GOAPGoal<BooleanWorldState>(name: "fly", conditions: fact([(9, true)]), priority: 1)
        let tasks = goalsScenario(engageChildren: [.primitive(pickup)])
        let result = planner.planHierarchically(from: allClear, goals: [fly, report], tasks: tasks)
        guard case .failure(let error) = result else { return XCTFail("expected failure") }
        XCTAssertEqual(error, .refinementFailed(subPlanner: "engage", depth: 1))

        let none = planner.planHierarchically(from: allClear, goals: [], tasks: tasks)
        guard case .failure(let empty) = none else { return XCTFail("expected failure") }
        XCTAssertEqual(empty, .noPlan)
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
