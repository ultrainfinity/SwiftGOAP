import XCTest
@testable import SwiftGOAP

/// `GOAPAgent` decides, update by update, which action should be running,
/// from nothing but the observed state the caller hands it.
final class GOAPAgentTests: XCTestCase {
    typealias Act = BasicAction<BooleanWorldState>
    typealias Agent = GOAPAgent<Act>

    // MARK: - Fixtures

    // Facts: 0=hasGun, 1=gunLoaded, 2=enemyDead, 3=hasAmmo, 4=knifeDrawn, 5=unrelated
    private let pickup = Act(
        name: "pickupGun",
        preconditions: BooleanWorldState.facts([(0, false)]),
        effects: BooleanWorldState.facts([(0, true)])
    )
    private let load = Act(
        name: "loadGun",
        preconditions: BooleanWorldState.facts([(0, true), (1, false), (3, true)]),
        effects: BooleanWorldState.facts([(1, true)])
    )
    private let shoot = Act(
        name: "shootEnemy",
        preconditions: BooleanWorldState.facts([(0, true), (1, true)]),
        effects: BooleanWorldState.facts([(1, false), (2, true)])
    )
    private let drawKnife = Act(
        name: "drawKnife", cost: 3,
        preconditions: BooleanWorldState.facts([(4, false)]),
        effects: BooleanWorldState.facts([(4, true)])
    )
    private let stab = Act(
        name: "stab", cost: 3,
        preconditions: BooleanWorldState.facts([(4, true)]),
        effects: BooleanWorldState.facts([(2, true)])
    )
    private var gunRoute: [Act] { [pickup, load, shoot] }
    private var bothRoutes: [Act] { [pickup, load, shoot, drawKnife, stab] }

    private let kill = GOAPGoal<BooleanWorldState>(
        name: "kill", conditions: BooleanWorldState.facts([(2, true)]), priority: 10
    )

    private func world(
        gun: Bool = false, loaded: Bool = false, dead: Bool = false,
        ammo: Bool = true, knife: Bool = false, other: Bool = false
    ) -> BooleanWorldState {
        BooleanWorldState.facts([(0, gun), (1, loaded), (2, dead), (3, ammo), (4, knife), (5, other)])
    }

    /// A world that does what the agent's current action predicts, after
    /// `duration` updates, and keeps a log of what the agent asked for.
    private struct Simulation<A: GOAPAction> {
        var agent: GOAPAgent<A>
        var world: A.State
        var duration = 1
        var progress = 0
        var log: [String] = []

        @discardableResult
        mutating func step(elapsed: Int = 1) -> GOAPAgentUpdate<A> {
            let update = agent.update(observing: world, elapsed: elapsed)
            record(update)
            if let current = update.current {
                progress += 1
                if progress >= duration {
                    world = world.applying(current.effects)
                    progress = 0
                }
            }
            return update
        }

        mutating func record(_ update: GOAPAgentUpdate<A>) {
            if let ended = update.ended {
                log.append("-\(ended.action.name):\(ended.reason)")
                progress = 0
            }
            if let started = update.started {
                log.append("+\(started.name)")
                progress = 0
            }
        }

        /// Steps until the agent stops running, or `limit` updates.
        mutating func run(limit: Int = 50) {
            for _ in 0..<limit {
                if step().status != .running { return }
            }
        }
    }

    private func events<A>(_ update: GOAPAgentUpdate<A>) -> [String] {
        var out: [String] = []
        if let ended = update.ended { out.append("-\(ended.action.name):\(ended.reason)") }
        if let started = update.started { out.append("+\(started.name)") }
        return out
    }

    // MARK: - Following a plan

    func testFirstUpdateStartsTheFirstAction() {
        var agent = Agent(goals: [kill], actions: gunRoute)
        XCTAssertNil(agent.currentAction)

        let update = agent.update(observing: world())

        XCTAssertNil(update.ended)
        XCTAssertEqual(update.started?.name, "pickupGun")
        XCTAssertEqual(update.current?.name, "pickupGun")
        XCTAssertEqual(update.goal?.name, "kill")
        XCTAssertEqual(update.status, .running)
        XCTAssertEqual(update.search, .firstUpdate)
        XCTAssertFalse(update.isHeldByInertia)
    }

    func testAgentExposesWhatItIsDoing() {
        var agent = Agent(goals: [kill], actions: gunRoute)
        agent.update(observing: world())

        XCTAssertEqual(agent.status, .running)
        XCTAssertEqual(agent.currentGoal?.name, "kill")
        XCTAssertEqual(agent.currentAction?.name, "pickupGun")
        XCTAssertEqual(agent.plan?.actions.map(\.name), ["pickupGun", "loadGun", "shootEnemy"])
        XCTAssertEqual(agent.stepIndex, 0)
        XCTAssertEqual(agent.lastObservation, world())
        XCTAssertEqual(agent.time, 1)
    }

    func testObedientWorldIsLedToTheGoal() {
        var sim = Simulation(agent: Agent(goals: [kill], actions: gunRoute), world: world())
        sim.run()

        XCTAssertEqual(sim.log, [
            "+pickupGun", "-pickupGun:completed",
            "+loadGun", "-loadGun:completed",
            "+shootEnemy", "-shootEnemy:completed",
        ])
        XCTAssertEqual(sim.agent.status, .idle)
        XCTAssertNil(sim.agent.currentAction)
        XCTAssertNil(sim.agent.currentGoal)
        XCTAssertEqual(sim.agent.diagnostics.searchCount, 1)
    }

    func testActionsThatTakeSeveralUpdatesAreNotRestarted() {
        var sim = Simulation(agent: Agent(goals: [kill], actions: gunRoute), world: world(), duration: 4)
        sim.run()

        XCTAssertEqual(sim.log.filter { $0.hasPrefix("+") }, ["+pickupGun", "+loadGun", "+shootEnemy"])
        XCTAssertEqual(sim.agent.diagnostics.searchCount, 1)
        XCTAssertEqual(sim.agent.time, 13)    // three actions of four updates, and one to notice the end
    }

    func testUnchangedWorldCostsNoSearchAndChangesNothing() {
        var agent = Agent(goals: [kill], actions: gunRoute)
        agent.update(observing: world())

        for _ in 0..<5 {
            let update = agent.update(observing: world())
            XCTAssertEqual(events(update), [])
            XCTAssertEqual(update.current?.name, "pickupGun")
            XCTAssertNil(update.search)
        }
        XCTAssertEqual(agent.diagnostics.searchCount, 1)
    }

    func testNoGoalsMeansIdle() {
        var agent = Agent(goals: [], actions: gunRoute)
        let update = agent.update(observing: world())

        XCTAssertEqual(update.status, .idle)
        XCTAssertNil(update.current)
        XCTAssertNil(update.search)
    }

    func testObedientWorldReachesEveryPlannableRandomGoal() {
        var rng = PropertyBasedTests.SplitMix64(state: 0xA6E_27_F011_0E5)
        let numFacts = 7
        var reached = 0

        for iteration in 0..<200 {
            var actions: [Act] = []
            for i in 0..<Int.random(in: 2...7, using: &rng) {
                var pre: [(Int, Bool)] = []
                var eff: [(Int, Bool)] = []
                for fact in 0..<numFacts {
                    if Int.random(in: 0..<4, using: &rng) == 0 { pre.append((fact, Bool.random(using: &rng))) }
                    if Int.random(in: 0..<4, using: &rng) == 0 { eff.append((fact, Bool.random(using: &rng))) }
                }
                actions.append(Act(name: "a\(i)", cost: Int.random(in: 1...4, using: &rng),
                                   preconditions: BooleanWorldState.facts(pre),
                                   effects: BooleanWorldState.facts(eff)))
            }
            let start = BooleanWorldState.facts((0..<numFacts).map { ($0, Bool.random(using: &rng)) })
            var goalFacts: [(Int, Bool)] = []
            for fact in 0..<numFacts where Int.random(in: 0..<3, using: &rng) == 0 {
                goalFacts.append((fact, Bool.random(using: &rng)))
            }
            let goal = GOAPGoal<BooleanWorldState>(name: "g", conditions: BooleanWorldState.facts(goalFacts))
            let planner = GOAPPlanner<BooleanWorldState>(maxNodes: 5_000)
            let context = "iteration \(iteration)"

            let plan = planner.plan(from: start, goal: goal.conditions, actions: actions)
            var sim = Simulation(agent: Agent(goals: [goal], actions: actions, planner: planner), world: start)
            sim.run()

            guard let plan else {
                XCTAssertEqual(sim.agent.status, .stuck, context)
                XCTAssertEqual(sim.log, [], context)
                continue
            }
            reached += 1
            XCTAssertEqual(sim.agent.status, .idle, context)
            XCTAssertTrue(goal.isSatisfied(by: sim.world), context)
            // One search at most, and never more actions than the plan had.
            XCTAssertEqual(sim.agent.diagnostics.searchCount, plan.isEmpty ? 0 : 1, context)
            XCTAssertLessThanOrEqual(sim.log.filter { $0.hasPrefix("+") }.count, plan.count, context)
            XCTAssertTrue(sim.log.filter { $0.hasPrefix("-") }.allSatisfy { $0.hasSuffix(":completed") }, context)
        }
        XCTAssertGreaterThan(reached, 60)
    }

    // MARK: - The world not doing what was predicted

    func testWorldJumpingAheadSkipsSteps() {
        var agent = Agent(goals: [kill], actions: gunRoute)
        agent.update(observing: world())

        // Someone hands over a loaded gun.
        let update = agent.update(observing: world(gun: true, loaded: true))

        XCTAssertEqual(events(update), ["-pickupGun:completed", "+shootEnemy"])
        XCTAssertNil(update.search)
        XCTAssertEqual(agent.stepIndex, 2)
        XCTAssertEqual(agent.diagnostics.searchCount, 1)
    }

    func testWorldReachingTheGoalByItselfEndsThePlan() {
        var agent = Agent(goals: [kill], actions: gunRoute)
        agent.update(observing: world())

        let update = agent.update(observing: world(dead: true))

        XCTAssertEqual(events(update), ["-pickupGun:completed"])
        XCTAssertEqual(update.status, .idle)
        XCTAssertNil(update.current)
        XCTAssertNil(update.search)
    }

    func testUndoneProgressFallsBackWithoutASearch() {
        var agent = Agent(goals: [kill], actions: gunRoute)
        agent.update(observing: world())
        agent.update(observing: world(gun: true))
        agent.update(observing: world(gun: true, loaded: true))
        XCTAssertEqual(agent.currentAction?.name, "shootEnemy")

        // The gun gets unloaded again.
        let update = agent.update(observing: world(gun: true))

        XCTAssertEqual(events(update), ["-shootEnemy:invalidated", "+loadGun"])
        XCTAssertNil(update.search)
        XCTAssertEqual(agent.diagnostics.searchCount, 1)
    }

    func testFactsThePlanIgnoresChangeNothing() {
        var agent = Agent(goals: [kill], actions: gunRoute)
        agent.update(observing: world())

        for tick in 0..<6 {
            let update = agent.update(observing: world(other: tick % 2 == 0))
            XCTAssertEqual(events(update), [])
            XCTAssertNil(update.search)
        }
        XCTAssertEqual(agent.diagnostics.searchCount, 1)
    }

    func testRepeatedActionIsEndedAndStartedEachTime() {
        typealias Rich = BasicAction<ReferenceRichWorldState>
        let drink = Rich(
            name: "drink",
            preconditions: ["potions": .greaterThan(0)],
            effects: ["health": .add(30), "potions": .subtract(1)]
        )
        let healthy = GOAPGoal<ReferenceRichWorldState>(name: "healthy", conditions: ["health": .greaterThanOrEqual(100)])
        var sim = Simulation(
            agent: GOAPAgent(goals: [healthy], actions: [drink]),
            world: ReferenceRichWorldState(["health": 20, "potions": 5])
        )
        sim.run()

        XCTAssertEqual(sim.log, [
            "+drink", "-drink:completed", "+drink", "-drink:completed", "+drink", "-drink:completed",
        ])
        XCTAssertEqual(sim.agent.diagnostics.searchCount, 1)
        XCTAssertEqual(sim.agent.status, .idle)
    }

    func testBrokenPlanIsReplacedByAnotherRoute() {
        var agent = Agent(goals: [kill], actions: bothRoutes)
        agent.update(observing: world())
        agent.update(observing: world(gun: true))
        XCTAssertEqual(agent.currentAction?.name, "loadGun")

        // The ammo is gone: nothing left of the gun plan works.
        let update = agent.update(observing: world(gun: true, ammo: false))

        XCTAssertEqual(events(update), ["-loadGun:invalidated", "+drawKnife"])
        XCTAssertEqual(update.search, .planInvalidated)
        XCTAssertEqual(agent.plan?.actions.map(\.name), ["drawKnife", "stab"])
    }

    func testBrokenPlanWithNoOtherRouteLeavesTheAgentStuck() {
        var agent = Agent(goals: [kill], actions: gunRoute)
        agent.update(observing: world())
        agent.update(observing: world(gun: true))

        let update = agent.update(observing: world(gun: true, ammo: false))

        XCTAssertEqual(events(update), ["-loadGun:invalidated"])
        XCTAssertEqual(update.status, .stuck)
        XCTAssertNil(update.current)
        XCTAssertNil(update.goal)
    }

    func testNewPlanThatBeginsWithTheRunningActionDoesNotRestartIt() {
        // Facts: 0=near, 1=loaded, 2=dead, 3=hasKnife
        let approach = Act(name: "approach",
                           preconditions: BooleanWorldState.facts([(0, false)]),
                           effects: BooleanWorldState.facts([(0, true)]))
        let fire = Act(name: "fire",
                       preconditions: BooleanWorldState.facts([(0, true), (1, true)]),
                       effects: BooleanWorldState.facts([(2, true)]))
        let slash = Act(name: "slash", cost: 3,
                        preconditions: BooleanWorldState.facts([(0, true), (3, true)]),
                        effects: BooleanWorldState.facts([(2, true)]))
        func far(loaded: Bool) -> BooleanWorldState {
            BooleanWorldState.facts([(0, false), (1, loaded), (2, false), (3, true)])
        }
        var agent = Agent(goals: [kill], actions: [approach, fire, slash])
        agent.update(observing: far(loaded: true))
        XCTAssertEqual(agent.plan?.actions.map(\.name), ["approach", "fire"])

        // The gun empties on the way. The plan changes; the walking doesn't.
        let update = agent.update(observing: far(loaded: false))

        XCTAssertEqual(events(update), [])
        XCTAssertEqual(update.current?.name, "approach")
        XCTAssertEqual(update.search, .planInvalidated)
        XCTAssertEqual(agent.plan?.actions.map(\.name), ["approach", "slash"])
    }

    // MARK: - Inertia

    func testInertiaKeepsAnActionThroughAFlicker() {
        var agent = Agent(goals: [kill], actions: bothRoutes, inertia: { $0.name == "loadGun" ? 3 : 0 })
        agent.update(observing: world())                // t=1  pickupGun
        agent.update(observing: world(gun: true))       // t=2  loadGun begins

        // The ammo reading drops out for one update, then comes back.
        let dropped = agent.update(observing: world(gun: true, ammo: false))    // t=3
        XCTAssertEqual(events(dropped), [])
        XCTAssertTrue(dropped.isHeldByInertia)
        XCTAssertEqual(dropped.current?.name, "loadGun")

        let back = agent.update(observing: world(gun: true))                    // t=4
        XCTAssertTrue(back.isHeldByInertia)

        let after = agent.update(observing: world(gun: true))                   // t=5
        XCTAssertFalse(after.isHeldByInertia)
        XCTAssertEqual(events(after), [])
        XCTAssertEqual(after.current?.name, "loadGun")
        XCTAssertEqual(agent.diagnostics.searchCount, 1)
    }

    func testWithoutInertiaTheSameFlickerSwitchesRoutes() {
        var agent = Agent(goals: [kill], actions: bothRoutes)
        agent.update(observing: world())
        agent.update(observing: world(gun: true))

        let dropped = agent.update(observing: world(gun: true, ammo: false))

        XCTAssertEqual(events(dropped), ["-loadGun:invalidated", "+drawKnife"])
        XCTAssertEqual(agent.diagnostics.searchCount, 2)
    }

    func testInertiaHoldsCompletionUntilTheWindowCloses() {
        var agent = Agent(goals: [kill], actions: gunRoute, inertia: { _ in 3 })
        agent.update(observing: world())                                    // t=1  pickupGun begins

        // The gun is in hand at once, but the action is kept for its minimum time.
        XCTAssertTrue(agent.update(observing: world(gun: true)).isHeldByInertia)    // t=2
        XCTAssertTrue(agent.update(observing: world(gun: true)).isHeldByInertia)    // t=3
        XCTAssertEqual(agent.currentAction?.name, "pickupGun")

        // The window closes; the agent re-reads the world though it has not changed.
        let update = agent.update(observing: world(gun: true))                      // t=4
        XCTAssertFalse(update.isHeldByInertia)
        XCTAssertEqual(events(update), ["-pickupGun:completed", "+loadGun"])
    }

    func testGoalReachedDuringInertiaIsNoticedAfterwards() {
        var agent = Agent(goals: [kill], actions: gunRoute, inertia: { _ in 2 })
        agent.update(observing: world())

        let held = agent.update(observing: world(dead: true))
        XCTAssertTrue(held.isHeldByInertia)
        XCTAssertEqual(held.status, .running)

        let update = agent.update(observing: world(dead: true))
        XCTAssertEqual(events(update), ["-pickupGun:completed"])
        XCTAssertEqual(update.status, .idle)
    }

    func testFailureReportIsNotHeldByInertia() {
        var agent = Agent(goals: [kill], actions: bothRoutes, inertia: { _ in 100 })
        let first = agent.update(observing: world())

        agent.reportFailure(of: first.current!)
        let update = agent.update(observing: world())

        XCTAssertFalse(update.isHeldByInertia)
        XCTAssertEqual(events(update), ["-pickupGun:failed", "+drawKnife"])
    }

    func testResetIsNotHeldByInertia() {
        var agent = Agent(goals: [kill], actions: gunRoute, inertia: { _ in 100 })
        agent.update(observing: world())

        agent.reset()
        let update = agent.update(observing: world())

        XCTAssertFalse(update.isHeldByInertia)
        XCTAssertEqual(events(update), ["-pickupGun:cancelled", "+pickupGun"])
        XCTAssertEqual(update.search, .requested)
    }

    func testInertiaIsMeasuredInElapsedUnits() {
        var agent = Agent(goals: [kill], actions: gunRoute, inertia: { _ in 100 })
        agent.update(observing: world(), elapsed: 16)                       // t=16

        XCTAssertTrue(agent.update(observing: world(gun: true), elapsed: 16).isHeldByInertia)    // t=32
        // No time passes: still held, however many updates.
        XCTAssertTrue(agent.update(observing: world(gun: true), elapsed: 0).isHeldByInertia)
        XCTAssertEqual(agent.time, 32)

        // One long frame carries the agent past the window.
        let update = agent.update(observing: world(gun: true), elapsed: 90)                       // t=122
        XCTAssertFalse(update.isHeldByInertia)
        XCTAssertEqual(events(update), ["-pickupGun:completed", "+loadGun"])
    }

    // MARK: - Failure

    func testReportedFailureBansTheActionAndRoutesAroundIt() {
        var agent = Agent(goals: [kill], actions: bothRoutes)
        let first = agent.update(observing: world())

        agent.reportFailure(of: first.current!)
        let update = agent.update(observing: world())

        XCTAssertEqual(events(update), ["-pickupGun:failed", "+drawKnife"])
        XCTAssertEqual(update.search, .actionFailed)
        XCTAssertEqual(agent.diagnostics.bannedActions, [
            GOAPActionBan(name: "pickupGun", until: 32, consecutiveFailures: 1),
        ])
    }

    func testMutatorsDoNothingUntilTheNextUpdate() {
        var agent = Agent(goals: [kill], actions: bothRoutes)
        let first = agent.update(observing: world())

        agent.reportFailure(of: first.current!)
        XCTAssertEqual(agent.currentAction?.name, "pickupGun")
        XCTAssertEqual(agent.diagnostics.bannedActions, [])

        agent.reset()
        XCTAssertEqual(agent.currentAction?.name, "pickupGun")
        XCTAssertEqual(agent.status, .running)
    }

    func testOnlyRouteFailingLeavesTheAgentStuckUntilTheBanLifts() {
        var agent = Agent(goals: [kill], actions: gunRoute)
        let first = agent.update(observing: world())                // t=1
        agent.reportFailure(of: first.current!)

        let failed = agent.update(observing: world())               // t=2, banned until 32
        XCTAssertEqual(events(failed), ["-pickupGun:failed"])
        XCTAssertEqual(failed.status, .stuck)
        XCTAssertEqual(agent.diagnostics.unplannableGoals.map(\.goal), ["kill"])
        XCTAssertEqual(agent.diagnostics.searchCount, 2)

        // Nothing changes while the ban stands: no searching.
        for _ in 0..<10 { XCTAssertNil(agent.update(observing: world()).search) }       // t=12
        XCTAssertEqual(agent.diagnostics.searchCount, 2)

        let retried = agent.update(observing: world(), elapsed: 20)                     // t=32
        XCTAssertEqual(events(retried), ["+pickupGun"])
        XCTAssertEqual(retried.search, .banLifted)
        XCTAssertEqual(agent.diagnostics.bannedActions, [])
        XCTAssertEqual(agent.diagnostics.unplannableGoals.map(\.goal), [])
    }

    func testBanDoublesWithEachFailureInARowUpToTheCap() {
        var agent = Agent(
            goals: [kill], actions: gunRoute,
            policy: GOAPAgentPolicy(failureCooldown: 30, maxFailureCooldown: 100)
        )
        var lengths: [Int] = []
        var update = agent.update(observing: world())
        for _ in 0..<4 {
            agent.reportFailure(of: update.current!)
            agent.update(observing: world())
            let ban = agent.diagnostics.bannedActions[0]
            lengths.append(ban.until - agent.time)
            // Wait the ban out; the agent goes straight back to the only route.
            update = agent.update(observing: world(), elapsed: ban.until - agent.time)
            XCTAssertEqual(update.current?.name, "pickupGun")
        }

        XCTAssertEqual(lengths, [30, 60, 100, 100])
        XCTAssertEqual(agent.diagnostics.bannedActions, [])
    }

    func testCompletingAnActionForgivesItsFailures() {
        var agent = Agent(goals: [kill], actions: gunRoute)
        var update = agent.update(observing: world())
        agent.reportFailure(of: update.current!)
        agent.update(observing: world())
        update = agent.update(observing: world(), elapsed: 30)      // ban over, pickupGun again

        // This time it works.
        update = agent.update(observing: world(gun: true))
        XCTAssertEqual(events(update), ["-pickupGun:completed", "+loadGun"])

        // The gun is lost, pickupGun runs once more — and fails once more.
        update = agent.update(observing: world())
        XCTAssertEqual(events(update), ["-loadGun:invalidated", "+pickupGun"])
        agent.reportFailure(of: update.current!)
        agent.update(observing: world())

        XCTAssertEqual(agent.diagnostics.bannedActions.map(\.consecutiveFailures), [1])
    }

    func testFailureReportForAnotherActionIsIgnoredAndCounted() {
        var agent = Agent(goals: [kill], actions: bothRoutes)
        agent.update(observing: world())

        agent.reportFailure(of: shoot)      // not what is running
        let update = agent.update(observing: world())

        XCTAssertEqual(events(update), [])
        XCTAssertEqual(agent.diagnostics.staleFailureReports, 1)
        XCTAssertEqual(agent.diagnostics.bannedActions, [])
    }

    func testFailureReportWithNothingRunningIsIgnored() {
        var agent = Agent(goals: [kill], actions: gunRoute)
        agent.reportFailure(of: pickup)
        XCTAssertEqual(agent.diagnostics.staleFailureReports, 1)
        XCTAssertEqual(agent.update(observing: world()).started?.name, "pickupGun")
    }

    func testZeroCooldownTurnsBanningOff() {
        var agent = Agent(goals: [kill], actions: bothRoutes, policy: GOAPAgentPolicy(failureCooldown: 0))
        let first = agent.update(observing: world())

        agent.reportFailure(of: first.current!)
        let update = agent.update(observing: world())

        // The cheapest route still begins with the action that failed.
        XCTAssertEqual(events(update), ["-pickupGun:failed", "+pickupGun"])
        XCTAssertEqual(agent.diagnostics.bannedActions, [])
    }

    func testBanAppliesToGeneratedActions() {
        let all = bothRoutes
        var agent = Agent(goals: [kill], actionsFor: { _ in all })
        let first = agent.update(observing: world())
        XCTAssertEqual(first.current?.name, "pickupGun")

        agent.reportFailure(of: first.current!)
        XCTAssertEqual(agent.update(observing: world()).current?.name, "drawKnife")
    }

    // MARK: - No plan

    func testUnreachableGoalIsSearchedOnceWhileNothingChanges() {
        var agent = Agent(goals: [kill], actions: [pickup, load])
        let first = agent.update(observing: world())

        XCTAssertEqual(first.status, .stuck)
        XCTAssertEqual(first.search, .firstUpdate)
        XCTAssertNil(first.current)
        for _ in 0..<8 {
            let update = agent.update(observing: world())
            XCTAssertEqual(update.status, .stuck)
            XCTAssertNil(update.search)
        }
        XCTAssertEqual(agent.diagnostics.searchCount, 1)
    }

    func testStuckAgentExplainsItself() {
        var agent = Agent(goals: [kill], actions: [pickup, load])
        agent.update(observing: world())

        let failure = agent.diagnostics.unplannableGoals[0]
        XCTAssertEqual(failure.goal, "kill")
        XCTAssertEqual(failure.time, 1)
        XCTAssertEqual(failure.report.failure, .unreachable)
        // Nothing among the actions kills, so the planner did not search.
        XCTAssertEqual(failure.report.statistics.expandedNodes, 0)
        XCTAssertEqual(agent.diagnostics.lastSearch?.failure, .unreachable)
        XCTAssertEqual(agent.diagnostics.searchCount, 1)
        XCTAssertEqual(agent.description, "stuck: no plan for kill")
    }

    func testStuckAgentWhosePlannerSearchesAnywayReportsTheSearch() {
        var agent = Agent(goals: [kill], actions: [pickup, load], planner: GOAPPlanner(checksReachability: false))
        agent.update(observing: world())

        let failure = agent.diagnostics.unplannableGoals[0]
        XCTAssertEqual(failure.report.failure, .unreachable)
        XCTAssertEqual(failure.report.statistics.expandedNodes, 3)
        XCTAssertEqual(failure.report.statistics.reachedStates, 3)
        XCTAssertEqual(agent.description, "stuck: no plan for kill")
    }

    func testReplacingAListOfActionsWithAClosureLeavesNothingOfTheList() {
        // With the list the goal has a plan; the closure offers no way to shoot.
        var agent = Agent(goals: [kill], actions: [pickup, load, shoot])
        XCTAssertEqual(agent.update(observing: world()).current?.name, "pickupGun")

        let fewer = [pickup, load]
        agent.setActions(generatedBy: { _ in fewer })
        XCTAssertEqual(agent.update(observing: world()).status, .stuck)
        // A closure's actions are only known state by state: this was a search.
        XCTAssertEqual(agent.diagnostics.lastSearch?.statistics.expandedNodes, 3)

        // And back to a list, which is gone through beforehand.
        agent.setActions(fewer)
        XCTAssertEqual(agent.update(observing: world()).status, .stuck)
        XCTAssertEqual(agent.diagnostics.lastSearch?.statistics.expandedNodes, 0)
        agent.setActions([pickup, load, shoot])
        XCTAssertEqual(agent.update(observing: world()).current?.name, "pickupGun")
    }

    /// An agent given its actions as a list hands the planner the list; one
    /// given a closure hands it the closure. What they decide is the same.
    func testAnAgentDecidesTheSameWhetherItsActionsAreAListOrAClosure() {
        let actions = [pickup, load, shoot]
        let planner = GOAPPlanner<BooleanWorldState>(checksReachability: false)
        var listed = Agent(goals: [kill], actions: actions, planner: planner)
        var generated = Agent(goals: [kill], actionsFor: { _ in actions }, planner: planner)

        var state = world()
        for _ in 0..<8 {
            let one = listed.update(observing: state)
            let other = generated.update(observing: state)
            XCTAssertEqual(one.current?.name, other.current?.name)
            XCTAssertEqual(one.status, other.status)
            XCTAssertEqual(one.search, other.search)
            XCTAssertEqual(
                listed.diagnostics.lastSearch?.statistics, generated.diagnostics.lastSearch?.statistics
            )
            XCTAssertEqual(
                listed.diagnostics.lastSearch?.inapplicableActions, generated.diagnostics.lastSearch?.inapplicableActions
            )
            if let action = one.current { state = state.applying(action.effects) }
        }
        XCTAssertEqual(listed.status, .idle)

        // Replacing the list keeps it a list; a ban leaves the banned action out of it.
        let fewer = [pickup, load]
        listed.setActions(fewer)
        generated.setActions(generatedBy: { _ in fewer })
        XCTAssertEqual(listed.update(observing: world()).status, generated.update(observing: world()).status)
        XCTAssertEqual(listed.diagnostics.lastSearch?.statistics, generated.diagnostics.lastSearch?.statistics)
    }

    func testUnreachableGoalIsTriedAgainWhenTheWorldChanges() {
        var agent = Agent(goals: [kill], actions: [pickup, load])
        agent.update(observing: world())

        let update = agent.update(observing: world(other: true))

        XCTAssertEqual(update.search, .retry)
        XCTAssertEqual(update.status, .stuck)
        XCTAssertEqual(agent.diagnostics.searchCount, 2)
    }

    func testRetryIntervalLimitsHowOftenAChangingWorldCausesSearches() {
        var agent = Agent(goals: [kill], actions: [pickup, load], policy: GOAPAgentPolicy(retryInterval: 5))
        agent.update(observing: world())                            // t=1, searched

        var searchedAt: [Int] = []
        for tick in 2...12 {
            // An unrelated fact changes on every update.
            if agent.update(observing: world(other: tick % 2 == 0)).search != nil {
                searchedAt.append(agent.time)
            }
        }
        XCTAssertEqual(searchedAt, [6, 11])
    }

    func testNewActionsAreTriedAtOnceWhateverTheRetryInterval() {
        var agent = Agent(goals: [kill], actions: [pickup, load], policy: GOAPAgentPolicy(retryInterval: 1_000))
        XCTAssertEqual(agent.update(observing: world()).status, .stuck)

        agent.setActions(gunRoute)
        let update = agent.update(observing: world())

        XCTAssertEqual(events(update), ["+pickupGun"])
        XCTAssertEqual(update.search, .configurationChanged)
    }

    func testNodeLimitIsReportedAndABiggerPlannerTriedAtOnce() {
        var agent = Agent(
            goals: [kill], actions: gunRoute,
            planner: GOAPPlanner(maxNodes: 1), policy: GOAPAgentPolicy(retryInterval: 1_000)
        )
        XCTAssertEqual(agent.update(observing: world()).status, .stuck)
        XCTAssertEqual(agent.diagnostics.unplannableGoals[0].report.failure, .nodeLimitReached)

        agent.planner = GOAPPlanner(maxNodes: 10_000)
        let update = agent.update(observing: world())

        XCTAssertEqual(events(update), ["+pickupGun"])
        XCTAssertEqual(update.search, .configurationChanged)
    }

    func testReconsiderSearchesAgainThoughNothingChanged() {
        var agent = Agent(goals: [kill], actions: [pickup, load])
        agent.update(observing: world())
        XCTAssertNil(agent.update(observing: world()).search)

        agent.reconsider()
        let update = agent.update(observing: world())

        XCTAssertEqual(update.search, .requested)
        XCTAssertEqual(agent.diagnostics.searchCount, 2)
    }

    // MARK: - Several goals

    // Facts: 0=fed, 1=atPost, 2=hasFood, 3=rested
    private let walk = Act(name: "walkToPost",
                           preconditions: BooleanWorldState.facts([(1, false)]),
                           effects: BooleanWorldState.facts([(1, true)]))
    private let eat = Act(name: "eat",
                          preconditions: BooleanWorldState.facts([(0, false), (2, true)]),
                          effects: BooleanWorldState.facts([(0, true), (2, false)]))
    private let stayFed = GOAPGoal<BooleanWorldState>(
        name: "stayFed", conditions: BooleanWorldState.facts([(0, true)]), priority: 10
    )
    private let patrol = GOAPGoal<BooleanWorldState>(
        name: "patrol", conditions: BooleanWorldState.facts([(1, true)]), priority: 1
    )

    private func guardWorld(fed: Bool, atPost: Bool = false, food: Bool = true) -> BooleanWorldState {
        BooleanWorldState.facts([(0, fed), (1, atPost), (2, food), (3, false)])
    }

    func testSatisfiedGoalIsNotPursued() {
        // The existing multi-goal `plan` would return an empty plan for stayFed.
        var agent = Agent(goals: [stayFed, patrol], actions: [walk, eat])
        let update = agent.update(observing: guardWorld(fed: true))

        XCTAssertEqual(update.goal?.name, "patrol")
        XCTAssertEqual(update.started?.name, "walkToPost")
        XCTAssertEqual(agent.diagnostics.searchCount, 1)
    }

    func testEveryGoalSatisfiedIsIdleAndSearchesNothing() {
        var agent = Agent(goals: [stayFed, patrol], actions: [walk, eat])
        for _ in 0..<3 {
            let update = agent.update(observing: guardWorld(fed: true, atPost: true))
            XCTAssertEqual(update.status, .idle)
            XCTAssertNil(update.search)
        }
        XCTAssertEqual(agent.diagnostics.searchCount, 0)
        XCTAssertEqual(agent.description, "idle: every goal holds")
    }

    func testGoalThatStopsHoldingWakesAnIdleAgent() {
        var agent = Agent(goals: [stayFed, patrol], actions: [walk, eat])
        agent.update(observing: guardWorld(fed: true, atPost: true))

        let update = agent.update(observing: guardWorld(fed: false, atPost: true))

        XCTAssertEqual(events(update), ["+eat"])
        XCTAssertEqual(update.search, .goalBecameUnsatisfied)
        XCTAssertEqual(update.goal?.name, "stayFed")
    }

    func testMoreImportantGoalThatStopsHoldingTakesOver() {
        var agent = Agent(goals: [stayFed, patrol], actions: [walk, eat])
        agent.update(observing: guardWorld(fed: true))
        XCTAssertEqual(agent.currentAction?.name, "walkToPost")

        // On the way to the post the guard gets hungry.
        let hungry = agent.update(observing: guardWorld(fed: false))
        XCTAssertEqual(events(hungry), ["-walkToPost:preempted", "+eat"])
        XCTAssertEqual(hungry.search, .goalBecameUnsatisfied)
        XCTAssertEqual(hungry.goal?.name, "stayFed")

        // Fed again: back to the patrol, in the same update.
        let fed = agent.update(observing: guardWorld(fed: true, food: false))
        XCTAssertEqual(events(fed), ["-eat:completed", "+walkToPost"])
        XCTAssertEqual(fed.search, .goalReached)
        XCTAssertEqual(fed.goal?.name, "patrol")
    }

    func testMoreImportantGoalTakesOverOnceItBecomesReachable() {
        var agent = Agent(goals: [stayFed, patrol], actions: [walk, eat])
        // Hungry from the start, but there is nothing to eat.
        let first = agent.update(observing: guardWorld(fed: false, food: false))
        XCTAssertEqual(first.goal?.name, "patrol")
        XCTAssertEqual(agent.diagnostics.unplannableGoals.map(\.goal), ["stayFed"])
        XCTAssertEqual(agent.diagnostics.searchCount, 2)

        // Nothing changes: the hopeless goal is left alone.
        XCTAssertNil(agent.update(observing: guardWorld(fed: false, food: false)).search)

        // Food turns up.
        let update = agent.update(observing: guardWorld(fed: false, food: true))
        XCTAssertEqual(events(update), ["-walkToPost:preempted", "+eat"])
        XCTAssertEqual(update.search, .reconsidered)
        XCTAssertEqual(agent.diagnostics.unplannableGoals.map(\.goal), [])
    }

    func testGoalOfEqualOrLowerPriorityNeverInterrupts() {
        let rest = Act(name: "rest",
                       preconditions: BooleanWorldState.facts([(3, false)]),
                       effects: BooleanWorldState.facts([(3, true)]))
        let equal = GOAPGoal<BooleanWorldState>(
            name: "rested", conditions: BooleanWorldState.facts([(3, true)]), priority: 1
        )
        let lower = GOAPGoal<BooleanWorldState>(
            name: "restedLater", conditions: BooleanWorldState.facts([(3, true)]), priority: 0
        )
        var agent = Agent(goals: [patrol, equal, lower], actions: [walk, rest])
        agent.update(observing: guardWorld(fed: true))
        XCTAssertEqual(agent.currentGoal?.name, "patrol")

        // The world keeps changing; the others are never even searched.
        for tick in 0..<4 {
            let update = agent.update(observing: guardWorld(fed: tick % 2 == 0))
            XCTAssertEqual(events(update), [])
        }
        XCTAssertEqual(agent.diagnostics.searchCount, 1)
    }

    func testReachingAGoalMovesToTheNextInTheSameUpdate() {
        var agent = Agent(goals: [stayFed, patrol], actions: [walk, eat])
        agent.update(observing: guardWorld(fed: false))
        XCTAssertEqual(agent.currentAction?.name, "eat")

        let update = agent.update(observing: guardWorld(fed: true, food: false))

        XCTAssertEqual(events(update), ["-eat:completed", "+walkToPost"])
        XCTAssertEqual(update.status, .running)
        XCTAssertEqual(update.search, .goalReached)
    }

    func testAmongEqualPrioritiesTheGoalListedFirstIsTried() {
        let a = GOAPGoal<BooleanWorldState>(name: "a", conditions: BooleanWorldState.facts([(1, true)]), priority: 5)
        let b = GOAPGoal<BooleanWorldState>(name: "b", conditions: BooleanWorldState.facts([(0, true)]), priority: 5)

        var first = Agent(goals: [a, b], actions: [walk, eat])
        XCTAssertEqual(first.update(observing: guardWorld(fed: false)).goal?.name, "a")

        var second = Agent(goals: [b, a], actions: [walk, eat])
        XCTAssertEqual(second.update(observing: guardWorld(fed: false)).goal?.name, "b")
    }

    // MARK: - .maxUtility

    // Facts: 0=halfDone, 1=workDone, 2=rested, 3=quiet
    private let workFirst = Act(name: "workFirstHalf", cost: 4,
                                preconditions: BooleanWorldState.facts([(0, false)]),
                                effects: BooleanWorldState.facts([(0, true)]))
    private let workSecond = Act(name: "workSecondHalf", cost: 4,
                                 preconditions: BooleanWorldState.facts([(0, true), (1, false)]),
                                 effects: BooleanWorldState.facts([(1, true)]))
    private let nap = Act(name: "nap", cost: 4,
                          preconditions: BooleanWorldState.facts([(2, false)]),
                          effects: BooleanWorldState.facts([(2, true)]))
    private let powerNap = Act(name: "powerNap", cost: 1,
                               preconditions: BooleanWorldState.facts([(2, false), (3, true)]),
                               effects: BooleanWorldState.facts([(2, true)]))
    private let work = GOAPGoal<BooleanWorldState>(
        name: "work", conditions: BooleanWorldState.facts([(1, true)]), priority: 10
    )
    private let rest = GOAPGoal<BooleanWorldState>(
        name: "rest", conditions: BooleanWorldState.facts([(2, true)]), priority: 5
    )
    private var officeActions: [Act] { [workFirst, workSecond, nap, powerNap] }

    private func office(half: Bool = false, quiet: Bool = false) -> BooleanWorldState {
        BooleanWorldState.facts([(0, half), (1, false), (2, false), (3, quiet)])
    }

    func testMaxUtilityPicksTheBestScoreAmongUnsatisfiedGoals() {
        // Facts as in the guard world. Being fed already holds; walking is
        // worth 1 - 1 = 0.
        let cheap = GOAPGoal<BooleanWorldState>(
            name: "cheap", conditions: BooleanWorldState.facts([(1, true)]), priority: 1
        )
        var agent = Agent(goals: [stayFed, cheap], actions: [walk, eat], strategy: .maxUtility)
        let update = agent.update(observing: guardWorld(fed: true))

        XCTAssertEqual(update.goal?.name, "cheap")

        // work scores 10 - 8 = 2, rest 5 - 4 = 1.
        var worker = Agent(goals: [rest, work], actions: officeActions, strategy: .maxUtility)
        XCTAssertEqual(worker.update(observing: office()).goal?.name, "work")
        XCTAssertEqual(worker.diagnostics.searchCount, 2)
    }

    func testMaxUtilitySwitchesWhenAnotherGoalBecomesWorthMore() {
        var agent = Agent(goals: [work, rest], actions: officeActions, strategy: .maxUtility)
        agent.update(observing: office())
        XCTAssertEqual(agent.currentAction?.name, "workFirstHalf")

        // It goes quiet: a power nap makes rest worth 5 - 1 = 4, against 10 - 8 = 2.
        let update = agent.update(observing: office(quiet: true))

        XCTAssertEqual(events(update), ["-workFirstHalf:preempted", "+powerNap"])
        XCTAssertEqual(update.search, .reconsidered)
        XCTAssertEqual(update.goal?.name, "rest")
    }

    func testMaxUtilityCountsOnlyWhatIsLeftOfTheRunningPlan() {
        var agent = Agent(goals: [work, rest], actions: officeActions, strategy: .maxUtility)
        agent.update(observing: office())
        agent.update(observing: office(half: true))
        XCTAssertEqual(agent.currentAction?.name, "workSecondHalf")

        // With half the work done, work is worth 10 - 4 = 6: the nap's 4 no longer wins.
        let update = agent.update(observing: office(half: true, quiet: true))

        XCTAssertEqual(events(update), [])
        XCTAssertEqual(update.goal?.name, "work")
    }

    func testUtilitySwitchMarginKeepsTheRunningGoal() {
        var agent = Agent(
            goals: [work, rest], actions: officeActions, strategy: .maxUtility,
            policy: GOAPAgentPolicy(utilitySwitchMargin: 3)
        )
        agent.update(observing: office())

        // 4 does not beat 2 by more than 3.
        let update = agent.update(observing: office(quiet: true))

        XCTAssertEqual(events(update), [])
        XCTAssertEqual(update.goal?.name, "work")
    }

    // MARK: - Priorities at the ends of Int

    private let lastResort = GOAPGoal<BooleanWorldState>(
        name: "rest", conditions: BooleanWorldState.facts([(2, true)]), priority: .min
    )

    func testGoalOfLastResortRunsUnderMaxUtility() {
        // Int.min less the cost of a nap is out of Int's range; the score
        // stays at Int.min and the goal is still the one to pursue.
        var agent = Agent(goals: [lastResort], actions: [nap], strategy: .maxUtility)
        let update = agent.update(observing: office())

        XCTAssertEqual(update.status, .running)
        XCTAssertEqual(update.goal?.name, "rest")
        XCTAssertEqual(events(update), ["+nap"])
    }

    func testGoalOfLastResortYieldsToAnOrdinaryGoalAndFillsInForIt() {
        for goals in [[lastResort, work], [work, lastResort]] {
            var busy = Agent(goals: goals, actions: officeActions, strategy: .maxUtility)
            XCTAssertEqual(busy.update(observing: office()).goal?.name, "work")

            // Nothing leads to the work being done: the fallback takes over.
            var idle = Agent(goals: goals, actions: [nap], strategy: .maxUtility)
            XCTAssertEqual(idle.update(observing: office()).goal?.name, "rest")
        }
    }

    func testOrdinaryGoalPreemptsAGoalOfLastResort() {
        // The second half of the work cannot start yet, so the agent naps.
        var agent = Agent(goals: [lastResort, work], actions: [nap, workSecond], strategy: .maxUtility)
        XCTAssertEqual(events(agent.update(observing: office())), ["+nap"])

        // The running goal is worth Int.min less what is left of the nap.
        let update = agent.update(observing: office(half: true))

        XCTAssertEqual(events(update), ["-nap:preempted", "+workSecondHalf"])
        XCTAssertEqual(update.goal?.name, "work")
    }

    func testSwitchMarginOfAnySizeKeepsTheRunningGoal() {
        var agent = Agent(
            goals: [work, rest], actions: officeActions, strategy: .maxUtility,
            policy: GOAPAgentPolicy(utilitySwitchMargin: .max)
        )
        agent.update(observing: office())

        // The bar a challenger has to clear stops at Int.max.
        let update = agent.update(observing: office(quiet: true))

        XCTAssertEqual(events(update), [])
        XCTAssertEqual(update.goal?.name, "work")
    }

    // MARK: - Changing the configuration

    func testSettingTheSameGoalsEveryUpdateCostsNothing() {
        var agent = Agent(goals: [stayFed, patrol], actions: [walk, eat])
        agent.update(observing: guardWorld(fed: false, food: false))
        let searches = agent.diagnostics.searchCount

        for _ in 0..<5 {
            agent.setGoals([stayFed, patrol])
            let update = agent.update(observing: guardWorld(fed: false, food: false))
            XCTAssertEqual(events(update), [])
            XCTAssertNil(update.search)
        }
        XCTAssertEqual(agent.diagnostics.searchCount, searches)
    }

    func testRaisingAGoalsPriorityLetsItTakeOver() {
        let lowFed = GOAPGoal<BooleanWorldState>(
            name: "stayFed", conditions: BooleanWorldState.facts([(0, true)]), priority: 0
        )
        var agent = Agent(goals: [lowFed, patrol], actions: [walk, eat])
        agent.update(observing: guardWorld(fed: false))
        XCTAssertEqual(agent.currentGoal?.name, "patrol")

        agent.setGoals([stayFed, patrol])       // hunger now matters more
        let update = agent.update(observing: guardWorld(fed: false))

        XCTAssertEqual(events(update), ["-walkToPost:preempted", "+eat"])
        XCTAssertEqual(update.search, .configurationChanged)
        XCTAssertEqual(agent.currentGoal?.priority, 10)
    }

    func testRemovingTheRunningGoalCancelsItsAction() {
        var agent = Agent(goals: [stayFed, patrol], actions: [walk, eat])
        agent.update(observing: guardWorld(fed: false))
        XCTAssertEqual(agent.currentAction?.name, "eat")

        agent.setGoals([patrol])
        let update = agent.update(observing: guardWorld(fed: false))

        XCTAssertEqual(events(update), ["-eat:cancelled", "+walkToPost"])
        XCTAssertEqual(update.search, .configurationChanged)
    }

    func testChangedConditionsUnderTheSameNameTakeEffectAtTheNextUpdate() {
        var agent = Agent(goals: [patrol], actions: [walk, eat])
        agent.update(observing: guardWorld(fed: false))
        XCTAssertEqual(agent.currentAction?.name, "walkToPost")

        // "patrol" now means being fed. Same name, same priority, same world.
        let fed = BooleanWorldState.facts([(0, true)])
        agent.setGoals([GOAPGoal(name: "patrol", conditions: fed, priority: 1)])
        let update = agent.update(observing: guardWorld(fed: false))

        XCTAssertEqual(events(update), ["-walkToPost:invalidated", "+eat"])
        XCTAssertEqual(update.search, .configurationChanged)
        XCTAssertEqual(agent.currentGoal?.conditions, fed)
        XCTAssertFalse(update.goalChanged, "the goal is still the one called patrol")
    }

    func testNewActionsThatKeepTheRunningActionDoNotRestartIt() {
        var agent = Agent(goals: [kill], actions: gunRoute)
        agent.update(observing: world())

        agent.setActions(bothRoutes)
        let update = agent.update(observing: world())

        XCTAssertEqual(events(update), [])
        XCTAssertEqual(update.current?.name, "pickupGun")
        XCTAssertEqual(update.search, .configurationChanged)
    }

    func testNewActionsWithoutTheRunningActionReplaceIt() {
        var agent = Agent(goals: [kill], actions: bothRoutes)
        agent.update(observing: world())

        let knifeRoute = [drawKnife, stab]
        agent.setActions(generatedBy: { _ in knifeRoute })
        let update = agent.update(observing: world())

        XCTAssertEqual(events(update), ["-pickupGun:invalidated", "+drawKnife"])
    }

    func testChangingStrategyReconsidersGoals() {
        var agent = Agent(goals: [work, rest], actions: officeActions, strategy: .priority)
        agent.update(observing: office(quiet: true))
        XCTAssertEqual(agent.currentGoal?.name, "work")

        // By score, a power nap (5 - 1) beats the work (10 - 8).
        agent.setStrategy(.maxUtility)
        let update = agent.update(observing: office(quiet: true))

        XCTAssertEqual(update.goal?.name, "rest")
        XCTAssertEqual(update.search, .configurationChanged)
    }

    func testResetStartsFromScratch() {
        var agent = Agent(goals: [kill], actions: bothRoutes)
        let first = agent.update(observing: world())
        agent.reportFailure(of: first.current!)
        agent.update(observing: world())
        XCTAssertEqual(agent.currentAction?.name, "drawKnife")
        XCTAssertEqual(agent.diagnostics.bannedActions.count, 1)

        agent.reset()
        let update = agent.update(observing: world())

        // The ban is forgotten, so the cheaper gun route is back.
        XCTAssertEqual(events(update), ["-drawKnife:cancelled", "+pickupGun"])
        XCTAssertEqual(update.search, .requested)
        XCTAssertEqual(agent.diagnostics.bannedActions, [])
    }

    // MARK: - Values and determinism

    func testCopiesOfAnAgentBehaveAlike() {
        var original = Simulation(agent: Agent(goals: [kill], actions: bothRoutes), world: world(), duration: 2)
        original.step()
        original.step()

        var copy = original
        original.run()
        copy.run()

        XCTAssertEqual(original.log, copy.log)
        XCTAssertEqual(original.agent.time, copy.agent.time)
        XCTAssertFalse(original.log.isEmpty)
    }

    func testSameScriptGivesSameDecisions() {
        func script() -> [String] {
            var agent = Agent(goals: [stayFed, patrol], actions: [walk, eat], inertia: { _ in 2 })
            var out: [String] = []
            let frames = [
                guardWorld(fed: true), guardWorld(fed: false), guardWorld(fed: false, food: false),
                guardWorld(fed: true, food: false), guardWorld(fed: true, atPost: true, food: false),
                guardWorld(fed: false, atPost: true), guardWorld(fed: false, atPost: true),
                guardWorld(fed: true, atPost: true, food: false),
            ]
            for (i, frame) in frames.enumerated() {
                if i == 5 { agent.reportFailure(of: walk) }
                let update = agent.update(observing: frame)
                out.append(events(update).joined(separator: " ") + "|\(update.status)|\(String(describing: update.search))")
            }
            return out
        }
        XCTAssertEqual(script(), script())
    }

    func testRunningDescription() {
        var agent = Agent(goals: [kill], actions: bothRoutes)
        let first = agent.update(observing: world())
        XCTAssertEqual(agent.description, "running 'kill': step 1 of 3, pickupGun")

        agent.reportFailure(of: first.current!)
        agent.update(observing: world())
        XCTAssertEqual(agent.description, "running 'kill': step 1 of 2, drawKnife; banned: pickupGun")
    }

    // MARK: - Invariants under a world that does as it pleases

    func testDecisionsStayConsistentInARandomWorld() {
        var rng = PropertyBasedTests.SplitMix64(state: 0xC4A05_2026_12)
        let goals = [stayFed, patrol]
        let actions = [walk, eat]

        for run in 0..<40 {
            var agent = Agent(goals: goals, actions: actions, inertia: { _ in run % 3 })
            var previous: Act?

            for tick in 0..<60 {
                let state = BooleanWorldState.facts((0...3).map { ($0, Bool.random(using: &rng)) })
                if Int.random(in: 0..<10, using: &rng) == 0, let previous { agent.reportFailure(of: previous) }
                let update = agent.update(observing: state)
                let context = "run \(run), tick \(tick)"

                // Status and current action agree.
                XCTAssertEqual(update.current != nil, update.status == .running, context)
                XCTAssertEqual(update.current?.name, agent.currentAction?.name, context)
                if update.status == .idle {
                    XCTAssertTrue(goals.allSatisfy { $0.isSatisfied(by: state) }, context)
                }
                // Events describe exactly the change of current action.
                if let started = update.started {
                    XCTAssertEqual(started.name, update.current?.name, context)
                }
                if let ended = update.ended {
                    XCTAssertEqual(ended.action.name, previous?.name, context)
                } else if previous != nil {
                    // Nothing ended: whatever was running still is.
                    XCTAssertEqual(update.current?.name, previous?.name, context)
                    XCTAssertNil(update.started, context)
                }
                if previous == nil { XCTAssertNil(update.ended, context) }
                // Outside inertia, the action handed out can be carried out
                // here and is where the plan resumes.
                if let current = update.current, !update.isHeldByInertia {
                    XCTAssertTrue(state.satisfies(current.preconditions), context)
                    XCTAssertEqual(
                        agent.plan?.resumeIndex(from: state, goal: agent.currentGoal!.conditions),
                        agent.stepIndex, context
                    )
                    XCTAssertFalse(agent.currentGoal!.isSatisfied(by: state), context)
                }
                previous = update.current
            }
        }
    }

    // MARK: - Other state and action types

    private struct Counter: WorldState {
        var value: Int
        func satisfies(_ minimum: Int) -> Bool { value >= minimum }
        func applying(_ delta: Int) -> Counter { Counter(value: value + delta) }
        func heuristicDistance(to minimum: Int) -> Int { max(0, minimum - value) }
    }

    func testWorksWithAPlainWorldState() {
        let step = BasicAction<Counter>(name: "step", preconditions: 0, effects: 2)
        let enough = GOAPGoal<Counter>(name: "enough", conditions: 6)
        var sim = Simulation(agent: GOAPAgent(goals: [enough], actions: [step]), world: Counter(value: 0))
        sim.run()

        XCTAssertEqual(sim.log.filter { $0.hasPrefix("+") }.count, 3)
        XCTAssertEqual(sim.world.value, 6)
        XCTAssertEqual(sim.agent.status, .idle)
    }

    func testCompositeActionsAreHandedOverUnexpanded() {
        let engage = GOAPSubPlanner<Act>(
            name: "engage",
            preconditions: BooleanWorldState(),
            effects: BooleanWorldState.facts([(2, true)]),
            children: gunRoute.map { .primitive($0) }
        )
        var agent = GOAPAgent<GOAPTask<Act>>(goals: [kill], actions: [.subPlanner(engage)])
        let update = agent.update(observing: world())

        guard case .subPlanner(let handed)? = update.current else {
            return XCTFail("expected the sub-planner itself")
        }
        XCTAssertEqual(handed.name, "engage")
    }

    // MARK: - Living inside isolated types

    @MainActor
    private final class ViewModel {
        var agent: GOAPAgent<Act>
        var world: BooleanWorldState
        var performed: [String] = []

        init(agent: GOAPAgent<Act>, world: BooleanWorldState) {
            self.agent = agent
            self.world = world
        }

        func frame() {
            let update = agent.update(observing: world)
            if let current = update.current {
                performed.append(current.name)
                world = world.applying(current.effects)
            }
        }
    }

    private actor Brain {
        var agent: GOAPAgent<Act>

        init(agent: GOAPAgent<Act>) { self.agent = agent }

        func decide(seeing state: BooleanWorldState) -> String? {
            agent.update(observing: state).current?.name
        }
    }

    func testAgentCanLiveInAMainActorTypeAndInAnActor() async {
        let agent = Agent(goals: [kill], actions: gunRoute)
        let start = world()

        let performed = await MainActor.run { () -> [String] in
            let model = ViewModel(agent: agent, world: start)
            for _ in 0..<4 { model.frame() }
            return model.performed
        }
        XCTAssertEqual(performed, ["pickupGun", "loadGun", "shootEnemy"])

        let brain = Brain(agent: agent)
        let decision = await brain.decide(seeing: start)
        XCTAssertEqual(decision, "pickupGun")
    }

    func testDiagnosticsPrintUnderTheNamesTheyAreReadBy() {
        let agent = GOAPAgent<BasicAction<BooleanWorldState>>(goals: [], actions: [])
        let printed = String(describing: agent.diagnostics)
        for name in ["lastSearch: nil", "unplannableGoals: []", "bannedActions: []", "searchCount: 0", "staleFailureReports: 0"] {
            XCTAssertTrue(printed.contains(name), "\(name) is missing from \(printed)")
        }
        XCTAssertFalse(printed.contains("_"))
    }
}
