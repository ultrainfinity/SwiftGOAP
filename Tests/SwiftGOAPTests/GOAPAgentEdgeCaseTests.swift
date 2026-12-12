import XCTest
@testable import SwiftGOAP

/// The agent in the corners an independent review of it went looking in:
/// retries that fall due while a plan is running, goals rewritten under the
/// same name, limits of `Int`, what an update costs, and requests made while
/// inertia holds an action.
final class GOAPAgentEdgeCaseTests: XCTestCase {
    typealias World = BooleanWorldState
    typealias Act = BasicAction<World>
    typealias Agent = GOAPAgent<Act>

    // MARK: - Fixtures

    private func w(_ facts: [(Int, Bool)]) -> World { World.facts(facts) }

    private func act(_ name: String, cost: Int = 1, needs: [(Int, Bool)], gives: [(Int, Bool)]) -> Act {
        Act(name: name, cost: cost, preconditions: w(needs), effects: w(gives))
    }

    private func goal(_ name: String, _ facts: [(Int, Bool)], priority: Int = 1) -> GOAPGoal<World> {
        GOAPGoal(name: name, conditions: w(facts), priority: priority)
    }

    private func events<A>(_ update: GOAPAgentUpdate<A>) -> [String] {
        var out: [String] = []
        if let ended = update.ended { out.append("-\(ended.action.name):\(ended.reason)") }
        if let started = update.started { out.append("+\(started.name)") }
        return out
    }

    // Facts: 0=lowDone, 1=highDone, 2=keyAvailable
    private var work: Act { act("work", needs: [(0, false)], gives: [(0, true)]) }
    private var doHigh: Act { act("doHigh", needs: [(2, true)], gives: [(1, true)]) }
    private var low: GOAPGoal<World> { goal("low", [(0, true)], priority: 1) }
    private var high: GOAPGoal<World> { goal("high", [(1, true)], priority: 10) }
    private func keyWorld(_ key: Bool) -> World { w([(0, false), (1, false), (2, key)]) }

    // MARK: - A retry that falls due while another plan is running

    func testGoalThatBecameReachableTakesOverWhenItsRetryComesDue() {
        for strategy in [GoalSelectionStrategy.priority, .maxUtility] {
            var agent = Agent(
                goals: [high, low], actions: [work, doHigh], strategy: strategy,
                policy: GOAPAgentPolicy(retryInterval: 5)
            )
            XCTAssertEqual(events(agent.update(observing: keyWorld(false))), ["+work"])     // t=1
            let searches = agent.diagnostics.searchCount

            // The key turns up at t=2, too soon after the failed search, and
            // the world then stays as it is.
            for _ in 2...5 {
                let update = agent.update(observing: keyWorld(true))
                XCTAssertEqual(events(update), [], "\(strategy)")
                XCTAssertNil(update.search, "\(strategy)")
            }
            XCTAssertEqual(agent.diagnostics.searchCount, searches, "\(strategy)")

            let due = agent.update(observing: keyWorld(true))                               // t=6
            XCTAssertEqual(events(due), ["-work:preempted", "+doHigh"], "\(strategy)")
            XCTAssertEqual(due.search, .retry, "\(strategy)")
            XCTAssertEqual(due.goal?.name, "high", "\(strategy)")
        }
    }

    func testWorldChangeOnAnUpdateWithNoTimeElapsedIsNotLost() {
        var agent = Agent(goals: [high, low], actions: [work, doHigh])
        agent.update(observing: keyWorld(false))

        // The default retry interval is 1 and no time has passed.
        XCTAssertEqual(events(agent.update(observing: keyWorld(true), elapsed: 0)), [])

        let next = agent.update(observing: keyWorld(true))
        XCTAssertEqual(events(next), ["-work:preempted", "+doHigh"])
        XCTAssertEqual(next.search, .retry)
    }

    func testRetryThatComesDueFindsNothingAndWaitsForTheNextChange() {
        var agent = Agent(
            goals: [high, low], actions: [work, doHigh], policy: GOAPAgentPolicy(retryInterval: 3)
        )
        agent.update(observing: keyWorld(false))                                            // t=1
        // Something unrelated moves at t=2; the key is still missing.
        let moved = w([(0, false), (1, false), (2, false), (5, true)])
        for _ in 2...3 { XCTAssertNil(agent.update(observing: moved).search) }

        let due = agent.update(observing: moved)                                            // t=4
        XCTAssertEqual(due.search, .retry)
        XCTAssertEqual(events(due), [])

        let searches = agent.diagnostics.searchCount
        for _ in 0..<10 { agent.update(observing: moved) }
        XCTAssertEqual(agent.diagnostics.searchCount, searches, "the same question is not asked twice")
    }

    // MARK: - Goals rewritten under the same name

    func testUnplannableGoalRewrittenIntoOneThatHoldsLeavesTheAgentIdle() {
        // This used to adopt an empty plan and read its first action.
        let doG = act("doG", needs: [(3, true)], gives: [(0, true)])
        var agent = Agent(
            goals: [goal("g", [(0, true)])], actions: [doG], policy: GOAPAgentPolicy(retryInterval: 3)
        )
        XCTAssertEqual(agent.update(observing: w([(0, false), (1, false), (3, false)])).status, .stuck)
        let moved = w([(0, false), (1, true), (3, false)])
        XCTAssertEqual(agent.update(observing: moved).status, .stuck)

        agent.setGoals([goal("g", [(1, true)])])
        for _ in 0..<6 {
            let update = agent.update(observing: moved)
            XCTAssertEqual(update.status, .idle)
            XCTAssertNil(update.current)
        }
    }

    func testUnplannableGoalRewrittenIntoAReachableOneIsPlannedAtOnce() {
        let doG = act("doG", needs: [(3, true)], gives: [(0, true)])
        let other = act("other", needs: [(1, false)], gives: [(1, true)])
        var agent = Agent(
            goals: [goal("g", [(0, true)])], actions: [doG, other], policy: GOAPAgentPolicy(retryInterval: 50)
        )
        let world = w([(0, false), (1, false), (3, false)])
        XCTAssertEqual(agent.update(observing: world).status, .stuck)

        // Same name and priority, same world: only the conditions differ.
        agent.setGoals([goal("g", [(1, true)])])
        let update = agent.update(observing: world)

        XCTAssertEqual(events(update), ["+other"])
        XCTAssertEqual(update.status, .running)
    }

    /// A state whose conditions cannot be compared, so the agent cannot tell
    /// whether a goal was rewritten.
    private struct Level: WorldState {
        struct AtLeast: Sendable { let minimum: Int }
        var value: Int
        func satisfies(_ conditions: AtLeast) -> Bool { value >= conditions.minimum }
        func applying(_ delta: Int) -> Level { Level(value: value + delta) }
        func heuristicDistance(to conditions: AtLeast) -> Int { max(0, conditions.minimum - value) }
    }

    func testGoalsOfAStateWithIncomparableConditionsAreReReadEveryTime() {
        typealias Step = BasicAction<Level>
        let climb = Step(name: "climb", preconditions: .init(minimum: 0), effects: 1)
        var agent = GOAPAgent(
            goals: [GOAPGoal<Level>(name: "g", conditions: .init(minimum: 3))], actions: [climb]
        )
        XCTAssertEqual(events(agent.update(observing: Level(value: 0))), ["+climb"])
        let searches = agent.diagnostics.searchCount

        // The running goal now asks for less than the world already has.
        agent.setGoals([GOAPGoal<Level>(name: "g", conditions: .init(minimum: 0))])
        let update = agent.update(observing: Level(value: 0))

        XCTAssertEqual(events(update), ["-climb:completed"])
        XCTAssertEqual(update.status, .idle)
        XCTAssertEqual(agent.diagnostics.searchCount, searches, "re-reading the goals takes no search")
    }

    func testRewrittenRunningGoalOfSuchAStateIsPlannedForAgain() {
        typealias Step = BasicAction<Level>
        let climb = Step(name: "climb", preconditions: .init(minimum: 0), effects: 1)
        var agent = GOAPAgent(
            goals: [GOAPGoal<Level>(name: "g", conditions: .init(minimum: 2))], actions: [climb]
        )
        agent.update(observing: Level(value: 0))
        XCTAssertEqual(agent.plan?.count, 2)

        // The goal now asks for more than the plan in hand delivers. The plan
        // remembered for it must not be handed out again.
        agent.setGoals([GOAPGoal<Level>(name: "g", conditions: .init(minimum: 3))])
        let update = agent.update(observing: Level(value: 0))

        XCTAssertEqual(update.search, .planInvalidated)
        XCTAssertEqual(events(update), [], "the new plan begins with the action already running")
        XCTAssertEqual(agent.plan?.count, 3)
        XCTAssertEqual(agent.update(observing: Level(value: 0)).search, nil)
    }

    func testRewrittenUnplannableGoalOfSuchAStateNeedsReconsider() {
        typealias Step = BasicAction<Level>
        let climb = Step(name: "climb", preconditions: .init(minimum: 0), effects: 1)
        var agent = GOAPAgent(
            goals: [GOAPGoal<Level>(name: "g", conditions: .init(minimum: 1_000))], actions: [climb],
            planner: GOAPPlanner(maxNodes: 20)
        )
        // Too far for a search this small.
        XCTAssertEqual(agent.update(observing: Level(value: 0)).status, .stuck)
        let searches = agent.diagnostics.searchCount

        // It now asks for something within reach, but the agent cannot see
        // that the conditions changed: the old failure still stands.
        agent.setGoals([GOAPGoal<Level>(name: "g", conditions: .init(minimum: 2))])
        XCTAssertEqual(agent.update(observing: Level(value: 0)).status, .stuck)
        XCTAssertEqual(agent.diagnostics.searchCount, searches)

        agent.reconsider()
        let update = agent.update(observing: Level(value: 0))
        XCTAssertEqual(events(update), ["+climb"])
        XCTAssertEqual(update.search, .requested)
    }

    func testSettingGoalsThatAreAlreadySetIsFree() {
        let calls = Comparisons()
        typealias Step = BasicAction<Watched>
        let go = Step(name: "go", preconditions: w([(0, false)]), effects: w([(0, true)]))
        let goals = [GOAPGoal<Watched>(name: "g", conditions: w([(0, true)]))]
        var agent = GOAPAgent(goals: goals, actions: [go])
        let world = Watched(base: w([(0, false)]), calls: calls)
        agent.update(observing: world)

        calls.count = 0
        calls.satisfies = 0
        for _ in 0..<5 {
            agent.setGoals(goals)
            agent.update(observing: world)
        }
        XCTAssertEqual(calls.count, 5, "one state comparison per update")
        XCTAssertEqual(calls.satisfies, 0, "and nothing is re-read")

        // The same from code that knows nothing about the state's type.
        calls.count = 0
        calls.satisfies = 0
        for _ in 0..<5 {
            Self.install(goals, in: &agent)
            agent.update(observing: world)
        }
        XCTAssertEqual(calls.count, 5)
        XCTAssertEqual(calls.satisfies, 0)
    }

    /// Sets goals from generic code, where nothing is known about the
    /// state's conditions at the place of the call.
    private static func install<A: GOAPAction>(_ goals: [GOAPGoal<A.State>], in agent: inout GOAPAgent<A>) {
        agent.setGoals(goals)
    }

    func testRewrittenGoalIsNoticedFromGenericCodeToo() {
        let doG = act("doG", needs: [(3, true)], gives: [(0, true)])
        let other = act("other", needs: [(1, false)], gives: [(1, true)])
        var agent = Agent(goals: [goal("g", [(0, true)])], actions: [doG, other])
        let world = w([(0, false), (1, false), (3, false)])
        XCTAssertEqual(agent.update(observing: world).status, .stuck)

        Self.install([goal("g", [(1, true)])], in: &agent)
        let update = agent.update(observing: world)

        XCTAssertEqual(events(update), ["+other"])
        XCTAssertEqual(update.search, .configurationChanged)
    }

    func testRewrittenConditionsAreNoticedWhenTheyAreDictionaries() {
        typealias Step = BasicAction<RichWorldState>
        let never = Step(name: "never", preconditions: ["open": .equals(true)], effects: ["gold": .add(1)])
        let rest = Step(name: "rest", preconditions: [:], effects: ["rested": .set(true)])
        var agent = GOAPAgent(
            goals: [GOAPGoal<RichWorldState>(name: "g", conditions: ["gold": .greaterThanOrEqual(1)])],
            actions: [never, rest]
        )
        let world = RichWorldState(["open": false, "gold": 0, "rested": false])
        XCTAssertEqual(agent.update(observing: world).status, .stuck)
        let searches = agent.diagnostics.searchCount

        // The same goal again: nothing to do.
        agent.setGoals([GOAPGoal<RichWorldState>(name: "g", conditions: ["gold": .greaterThanOrEqual(1)])])
        XCTAssertNil(agent.update(observing: world).search)
        XCTAssertEqual(agent.diagnostics.searchCount, searches)

        agent.setGoals([GOAPGoal<RichWorldState>(name: "g", conditions: ["rested": .equals(true)])])
        XCTAssertEqual(events(agent.update(observing: world)), ["+rest"])
    }

    func testRewrittenRunningGoalIsPlannedAfreshThoughItsPlanStillReachesIt() {
        // The plan in hand happens to deliver what the goal now asks for, at
        // a hundred times the price of the plan made for it.
        let long1 = act("long1", cost: 50, needs: [(0, false)], gives: [(0, true)])
        let long2 = act("long2", cost: 50, needs: [(0, true)], gives: [(1, true), (2, true)])
        let cheap = act("cheap", cost: 1, needs: [(2, false)], gives: [(2, true)])
        var agent = Agent(goals: [goal("G", [(1, true)])], actions: [long1, long2, cheap])
        let world = w([(0, false), (1, false), (2, false)])
        agent.update(observing: world)
        XCTAssertEqual(agent.plan?.actions.map(\.name), ["long1", "long2"])

        agent.setGoals([goal("G", [(2, true)])])
        let update = agent.update(observing: world)

        XCTAssertEqual(events(update), ["-long1:invalidated", "+cheap"])
        XCTAssertEqual(update.search, .configurationChanged)
        XCTAssertEqual(agent.plan?.actions.map(\.name), ["cheap"])
    }

    // MARK: - Priorities that move every frame

    func testPrioritiesThatMoveEveryFrameCostNoSearchWhileTheWorldStands() {
        // Four goals one action away each. Each plan is found once; after
        // that a new set of priorities only re-scores the plans in hand.
        let actions = (0..<4).map { act("a\($0)", needs: [($0, false)], gives: [($0, true)]) }
        func goals(_ favourite: Int) -> [GOAPGoal<World>] {
            (0..<4).map { goal("g\($0)", [($0, true)], priority: $0 == favourite ? 50 : 10 + $0) }
        }
        let world = w((0..<4).map { ($0, false) })
        var agent = Agent(
            goals: goals(3), actions: actions, strategy: .maxUtility, policy: GOAPAgentPolicy(retryInterval: 10)
        )
        XCTAssertEqual(agent.update(observing: world).goal?.name, "g3")
        let searches = agent.diagnostics.searchCount
        XCTAssertEqual(searches, 4)

        for frame in 0..<12 {
            let favourite = frame % 4
            agent.setGoals(goals(favourite))
            let update = agent.update(observing: world)
            XCTAssertEqual(update.goal?.name, "g\(favourite)", "frame \(frame)")
            XCTAssertNil(update.search, "frame \(frame)")
        }
        XCTAssertEqual(agent.diagnostics.searchCount, searches)
    }

    // MARK: - Plans remembered from a state the world has since left

    // Facts: 0=aDone, 1=bDone, 2=tick, 3=shortcutOpen
    private var doA: Act { act("doA", needs: [(0, false)], gives: [(0, true)]) }
    private var doB: Act { act("doB", cost: 5, needs: [(1, false)], gives: [(1, true)]) }
    private func aAndB(a: Int, b: Int = 5) -> [GOAPGoal<World>] {
        [goal("A", [(0, true)], priority: a), goal("B", [(1, true)], priority: b)]
    }
    private func ticking(_ tick: Bool, shortcut: Bool = false) -> World {
        w([(0, false), (1, false), (2, tick), (3, shortcut)])
    }

    func testGoalWithARememberedPlanTakesOverAsSoonAsItsPriorityRises() {
        // The retry interval must not hold back a goal the agent has a plan
        // for: it is there to keep failed searches from being repeated.
        for strategy in [GoalSelectionStrategy.priority, .maxUtility] {
            var agent = Agent(
                goals: aAndB(a: 1, b: 20), actions: [doA, doB], strategy: strategy,
                policy: GOAPAgentPolicy(retryInterval: 50)
            )
            XCTAssertEqual(agent.update(observing: ticking(false)).goal?.name, "B", "\(strategy)")     // t=1

            agent.setGoals(aAndB(a: 100, b: 20))
            XCTAssertEqual(agent.update(observing: ticking(false)).goal?.name, "A", "\(strategy)")     // t=2
            XCTAssertEqual(events(agent.update(observing: ticking(true))), [], "\(strategy)")          // t=3

            // B outranks A again, two updates after the world last moved.
            agent.setGoals(aAndB(a: 1, b: 20))
            let update = agent.update(observing: ticking(true))                                         // t=4
            XCTAssertEqual(events(update), ["-doA:preempted", "+doB"], "\(strategy)")
            XCTAssertEqual(update.search, .configurationChanged, "\(strategy)")
        }
    }

    func testPlanThatStillFitsJudgesItsGoalWithoutASearchWhileTheWorldTicks() {
        var agent = Agent(
            goals: aAndB(a: 100, b: 20), actions: [doA, doB], strategy: .maxUtility,
            policy: GOAPAgentPolicy(retryInterval: 50)
        )
        XCTAssertEqual(agent.update(observing: ticking(false)).goal?.name, "A")                         // t=1
        let searches = agent.diagnostics.searchCount
        XCTAssertEqual(searches, 2)

        // Something B does not care about changes on every update.
        for time in 2...50 {
            XCTAssertNil(agent.update(observing: ticking(time % 2 == 0)).search, "t=\(time)")
        }
        XCTAssertEqual(agent.diagnostics.searchCount, searches)

        // After the interval B's plan is looked for again, once — in a
        // world other than the one it was made in, where it would still stand.
        agent.update(observing: ticking(true))                                                          // t=51
        XCTAssertEqual(agent.diagnostics.searchCount, searches + 1)
        for time in 52...60 { agent.update(observing: ticking(time % 2 == 0)) }
        XCTAssertEqual(agent.diagnostics.searchCount, searches + 1)
    }

    func testPlanPutOffIsLookedForAgainWhenItsTimeComesThoughTheWorldStandsStill() {
        var agent = Agent(
            goals: aAndB(a: 100, b: 20), actions: [doA, doB], strategy: .maxUtility,
            policy: GOAPAgentPolicy(retryInterval: 10)
        )
        agent.update(observing: ticking(false))                                                         // t=1
        let searches = agent.diagnostics.searchCount
        agent.update(observing: ticking(true))                                                          // t=2
        for _ in 3...10 { XCTAssertNil(agent.update(observing: ticking(true)).search) }
        XCTAssertEqual(agent.diagnostics.searchCount, searches)

        XCTAssertEqual(agent.update(observing: ticking(true)).search, .retry)                           // t=11
        XCTAssertEqual(agent.diagnostics.searchCount, searches + 1)
        for _ in 0..<20 { XCTAssertNil(agent.update(observing: ticking(true)).search) }
    }

    func testPlanThatNoLongerFitsIsLookedForAgainAtOnce() {
        // B's remembered plan goes through a shortcut that then closes.
        let shortcut = act("shortcut", cost: 1, needs: [(1, false), (3, true)], gives: [(1, true)])
        var agent = Agent(
            goals: aAndB(a: 100, b: 20), actions: [doA, doB, shortcut], strategy: .maxUtility,
            policy: GOAPAgentPolicy(retryInterval: 50)
        )
        agent.update(observing: ticking(false, shortcut: true))                                         // t=1
        agent.setGoals(aAndB(a: 1, b: 20))
        let update = agent.update(observing: ticking(false, shortcut: false))                           // t=2

        XCTAssertEqual(events(update), ["-doA:preempted", "+doB"])
        XCTAssertEqual(agent.plan?.actions.map(\.name), ["doB"])
    }

    func testGoalThatWinsOnAnOlderPlanIsAdoptedWithAFreshOne() {
        // B's remembered plan still works, but a shortcut has opened since.
        let shortcut = act("shortcut", cost: 1, needs: [(1, false), (3, true)], gives: [(1, true)])
        for strategy in [GoalSelectionStrategy.priority, .maxUtility] {
            var agent = Agent(
                goals: aAndB(a: 1, b: 20), actions: [doA, doB, shortcut], strategy: strategy,
                policy: GOAPAgentPolicy(retryInterval: 50)
            )
            XCTAssertEqual(agent.update(observing: ticking(false)).current?.name, "doB", "\(strategy)")  // t=1
            agent.setGoals(aAndB(a: 100, b: 20))
            agent.update(observing: ticking(false))                                                       // t=2
            XCTAssertEqual(agent.currentGoal?.name, "A", "\(strategy)")

            agent.setGoals(aAndB(a: 1, b: 20))
            let update = agent.update(observing: ticking(false, shortcut: true))                          // t=3
            XCTAssertEqual(events(update), ["-doA:preempted", "+shortcut"], "\(strategy)")
            XCTAssertEqual(agent.plan?.totalCost, 1, "\(strategy)")
        }
    }

    // MARK: - A goal that changes without an action event

    // Facts: 0=atDoor, 1=inside, 2=waved, 3=keyFound
    private var approach: Act { act("approach", needs: [(0, false)], gives: [(0, true)]) }
    private var wave: Act { act("wave", needs: [(0, true)], gives: [(2, true)]) }
    private var enter: Act { act("enter", needs: [(0, true), (3, true)], gives: [(1, true)]) }
    private func door(key: Bool, atDoor: Bool = false) -> World {
        w([(0, atDoor), (1, false), (2, false), (3, key)])
    }

    func testGoalCanChangeWhileTheRunningActionCarriesOn() {
        let greet = goal("greet", [(2, true)], priority: 1)
        let getIn = goal("getIn", [(1, true)], priority: 10)
        var agent = Agent(goals: [getIn, greet], actions: [approach, wave, enter])

        let first = agent.update(observing: door(key: false))
        XCTAssertEqual(events(first), ["+approach"])
        XCTAssertEqual(first.goal?.name, "greet")
        XCTAssertTrue(first.goalChanged, "from no goal to one")

        XCTAssertFalse(agent.update(observing: door(key: false)).goalChanged)

        // Getting in becomes possible, and its plan begins with approaching too.
        let switched = agent.update(observing: door(key: true))
        XCTAssertEqual(events(switched), [], "the action is neither ended nor started again")
        XCTAssertEqual(switched.current?.name, "approach")
        XCTAssertEqual(switched.goal?.name, "getIn")
        XCTAssertTrue(switched.goalChanged)
        XCTAssertEqual(switched.search, .reconsidered)
        XCTAssertEqual(agent.plan?.actions.map(\.name), ["approach", "enter"])
    }

    func testRemovingTheRunningGoalKeepsAnActionTheNextGoalAlsoBeginsWith() {
        let greet = goal("greet", [(2, true)], priority: 5)
        let getIn = goal("getIn", [(1, true)], priority: 1)
        var agent = Agent(goals: [greet, getIn], actions: [approach, wave, enter])
        XCTAssertEqual(agent.update(observing: door(key: true)).goal?.name, "greet")

        agent.setGoals([getIn])
        let update = agent.update(observing: door(key: true))

        XCTAssertEqual(events(update), [])
        XCTAssertEqual(update.current?.name, "approach")
        XCTAssertEqual(update.goal?.name, "getIn")
        XCTAssertTrue(update.goalChanged)
    }

    func testGoalChangeIsReportedWhenAGoalIsReachedAndWhenHeld() {
        var agent = Agent(
            goals: [goal("greet", [(2, true)])], actions: [approach, wave], inertia: { _ in 3 }
        )
        XCTAssertTrue(agent.update(observing: door(key: false)).goalChanged)
        let held = agent.update(observing: door(key: false))
        XCTAssertTrue(held.isHeldByInertia)
        XCTAssertFalse(held.goalChanged)

        let done = agent.update(observing: w([(0, true), (1, false), (2, true), (3, false)]), elapsed: 5)
        XCTAssertEqual(done.status, .idle)
        XCTAssertTrue(done.goalChanged, "from a goal to none")
    }

    func testCompletedActionStaysCompletedWhenAnotherGoalTakesOverInTheSameUpdate() {
        let greet = goal("greet", [(2, true)], priority: 1)
        let getIn = goal("getIn", [(1, true)], priority: 10)
        var agent = Agent(goals: [getIn, greet], actions: [approach, wave, enter])
        XCTAssertEqual(events(agent.update(observing: door(key: false))), ["+approach"])

        // The agent arrives at the door and the key turns up, both at once.
        let update = agent.update(observing: door(key: true, atDoor: true))

        XCTAssertEqual(events(update), ["-approach:completed", "+enter"])
        XCTAssertEqual(update.goal?.name, "getIn")
        XCTAssertTrue(update.goalChanged)
    }

    // MARK: - Bans

    // Facts: 0=hasKey, 1=open, 2=loitered
    private var key: Act { act("key", needs: [(0, false)], gives: [(0, true)]) }
    private var open: Act { act("open", needs: [(0, true)], gives: [(1, true)]) }
    private var loiter: Act { act("loiter", needs: [(2, false)], gives: [(2, true)]) }
    private var shut: World { w([(0, false), (1, false), (2, false)]) }

    func testBanRunningOutWhileAnotherPlanRunsIsReportedAsSuch() {
        var agent = Agent(
            goals: [goal("openUp", [(1, true)], priority: 10), goal("pass", [(2, true)], priority: 1)],
            actions: [key, open, loiter],
            policy: GOAPAgentPolicy(failureCooldown: 3)
        )
        XCTAssertEqual(events(agent.update(observing: shut)), ["+key"])                    // t=1
        agent.reportFailure(of: key)
        XCTAssertEqual(events(agent.update(observing: shut)), ["-key:failed", "+loiter"])  // t=2, banned until 5
        for _ in 3...4 { XCTAssertNil(agent.update(observing: shut).search) }

        let lifted = agent.update(observing: shut)                                         // t=5
        XCTAssertEqual(events(lifted), ["-loiter:preempted", "+key"])
        XCTAssertEqual(lifted.search, .banLifted)
        XCTAssertEqual(agent.diagnostics.bannedActions, [])
    }

    func testBanThatLastsForeverDoesNotOverflow() {
        var agent = Agent(
            goals: [goal("openUp", [(1, true)])], actions: [key, open],
            policy: GOAPAgentPolicy(failureCooldown: .max, maxFailureCooldown: .max)
        )
        agent.update(observing: shut)
        agent.reportFailure(of: key)
        let update = agent.update(observing: shut)

        XCTAssertEqual(events(update), ["-key:failed"])
        XCTAssertEqual(update.status, .stuck)
        XCTAssertEqual(agent.diagnostics.bannedActions.map(\.until), [.max])
        for _ in 0..<5 { XCTAssertEqual(agent.update(observing: shut, elapsed: 1_000).status, .stuck) }
    }

    func testDoublingABanPastTheEndOfIntStopsThere() {
        var agent = Agent(
            goals: [goal("openUp", [(1, true)])], actions: [key, open],
            policy: GOAPAgentPolicy(failureCooldown: .max / 2 + 1, maxFailureCooldown: .max)
        )
        agent.update(observing: shut)
        agent.reportFailure(of: key)
        agent.update(observing: shut)
        XCTAssertEqual(agent.diagnostics.bannedActions.map(\.consecutiveFailures), [1])

        // Wait the first ban out, then fail again: the doubled ban ends at Int.max.
        XCTAssertEqual(events(agent.update(observing: shut, elapsed: .max)), ["+key"])
        XCTAssertEqual(agent.time, .max)
        agent.reportFailure(of: key)
        // At the end of time a ban is over the moment it begins.
        XCTAssertEqual(agent.update(observing: shut).status, .stuck)
        XCTAssertEqual(agent.time, .max)
    }

    func testCooldownOfIntMaxAloneIsStillCappedByTheCeiling() {
        // Banning for good takes both values: the ceiling defaults to 960.
        var agent = Agent(
            goals: [goal("openUp", [(1, true)])], actions: [key, open],
            policy: GOAPAgentPolicy(failureCooldown: .max)
        )
        agent.update(observing: shut)                       // t=1
        agent.reportFailure(of: key)
        agent.update(observing: shut)                       // t=2
        XCTAssertEqual(agent.diagnostics.bannedActions.map(\.until), [962])
    }

    func testCooldownCeilingBelowTheCooldownWins() {
        var agent = Agent(
            goals: [goal("openUp", [(1, true)])], actions: [key, open],
            policy: GOAPAgentPolicy(failureCooldown: 30, maxFailureCooldown: 4)
        )
        agent.update(observing: shut)                       // t=1
        agent.reportFailure(of: key)
        agent.update(observing: shut)                       // t=2
        XCTAssertEqual(agent.diagnostics.bannedActions.map(\.until), [6])
    }

    func testZeroCeilingAndNegativeValuesTurnBanningOff() {
        for policy in [
            GOAPAgentPolicy(failureCooldown: 30, maxFailureCooldown: 0),
            GOAPAgentPolicy(failureCooldown: -5, maxFailureCooldown: 100),
            GOAPAgentPolicy(failureCooldown: 30, maxFailureCooldown: -1),
        ] {
            var agent = Agent(goals: [goal("openUp", [(1, true)])], actions: [key, open], policy: policy)
            agent.update(observing: shut)
            agent.reportFailure(of: key)
            let update = agent.update(observing: shut)
            XCTAssertEqual(events(update), ["-key:failed", "+key"], "\(policy)")
            XCTAssertEqual(update.search, .actionFailed, "a failure is always planned around afresh")
            XCTAssertEqual(agent.diagnostics.bannedActions, [], "\(policy)")
        }
    }

    // MARK: - Time

    func testTimeStopsAtTheEndOfInt() {
        var agent = Agent(goals: [goal("openUp", [(1, true)])], actions: [key, open])
        agent.update(observing: shut, elapsed: .max)
        XCTAssertEqual(agent.time, .max)

        let update = agent.update(observing: shut)
        XCTAssertEqual(agent.time, .max)
        XCTAssertEqual(update.current?.name, "key")
    }

    // MARK: - The planner

    func testAssigningThePlannerItAlreadyHasChangesNothing() {
        let doG = act("doG", needs: [(3, true)], gives: [(0, true)])
        var agent = Agent(goals: [goal("g", [(0, true)])], actions: [doG])
        let world = w([(0, false), (3, false)])
        agent.update(observing: world)
        let searches = agent.diagnostics.searchCount

        for _ in 0..<5 {
            agent.planner.maxNodes = 10_000         // the default, again
            agent.planner = GOAPPlanner()
            XCTAssertNil(agent.update(observing: world).search)
        }
        XCTAssertEqual(agent.diagnostics.searchCount, searches)

        agent.planner.maxNodes = 20_000
        XCTAssertEqual(agent.update(observing: world).search, .configurationChanged)
    }

    // MARK: - What an update costs

    private final class Comparisons: @unchecked Sendable {
        var count = 0
        var satisfies = 0
    }

    /// A `BooleanWorldState` that counts how often it is compared.
    private struct Watched: WorldState {
        var base: World
        let calls: Comparisons

        static func == (lhs: Watched, rhs: Watched) -> Bool {
            lhs.calls.count += 1
            return lhs.base == rhs.base
        }
        func hash(into hasher: inout Hasher) { hasher.combine(base) }
        func satisfies(_ conditions: World) -> Bool {
            calls.satisfies += 1
            return base.satisfies(conditions)
        }
        func applying(_ effects: World) -> Watched { Watched(base: base.applying(effects), calls: calls) }
        func heuristicDistance(to conditions: World) -> Int { base.heuristicDistance(to: conditions) }
    }

    func testUnchangedUpdateCostsOneStateComparisonWhateverTheStatus() {
        typealias Step = BasicAction<Watched>

        // Stuck, with five goals none of which can be planned for.
        let stuckCalls = Comparisons()
        let never = Step(name: "never", preconditions: w([(7, true)]), effects: w([(0, true)]))
        let goals = (0..<5).map { GOAPGoal<Watched>(name: "g\($0)", conditions: w([($0, true)]), priority: $0) }
        var stuck = GOAPAgent(goals: goals, actions: [never])
        let nothing = Watched(base: w((0..<8).map { ($0, false) }), calls: stuckCalls)
        XCTAssertEqual(stuck.update(observing: nothing).status, .stuck)
        stuckCalls.count = 0
        XCTAssertEqual(stuck.update(observing: nothing).status, .stuck)
        XCTAssertEqual(stuckCalls.count, 1)

        // Running.
        let runningCalls = Comparisons()
        let go = Step(name: "go", preconditions: w([(0, false)]), effects: w([(0, true)]))
        var running = GOAPAgent(goals: [GOAPGoal<Watched>(name: "g", conditions: w([(0, true)]))], actions: [go])
        let start = Watched(base: w([(0, false)]), calls: runningCalls)
        running.update(observing: start)
        runningCalls.count = 0
        XCTAssertEqual(running.update(observing: start).status, .running)
        XCTAssertEqual(runningCalls.count, 1)

        // Idle.
        let idleCalls = Comparisons()
        var idle = GOAPAgent(goals: [GOAPGoal<Watched>(name: "g", conditions: w([(0, true)]))], actions: [go])
        let done = Watched(base: w([(0, true)]), calls: idleCalls)
        idle.update(observing: done)
        idleCalls.count = 0
        XCTAssertEqual(idle.update(observing: done).status, .idle)
        XCTAssertEqual(idleCalls.count, 1)
    }

    // MARK: - reconsider() while a plan is running

    func testReconsiderWhileAPlanRunsTriesTheGoalsThatCouldTakeOver() {
        var agent = Agent(goals: [high, low], actions: [work, doHigh])
        agent.update(observing: keyWorld(false))
        let searches = agent.diagnostics.searchCount
        XCTAssertNil(agent.update(observing: keyWorld(false)).search)

        agent.reconsider()
        let update = agent.update(observing: keyWorld(false))

        XCTAssertEqual(update.search, .requested)
        XCTAssertEqual(events(update), [])
        XCTAssertEqual(agent.diagnostics.searchCount, searches + 1, "only the goal that outranks the running one")
    }

    // MARK: - Requests made while inertia holds an action

    func testRequestsMadeDuringInertiaAreActedOnWhenItEnds() {
        // New actions: the plan is made again once the window closes.
        var replanned = Agent(goals: [low], actions: [work], inertia: { _ in 3 })
        replanned.update(observing: keyWorld(false))                                        // t=1
        let other = act("otherWork", needs: [(0, false)], gives: [(0, true)])
        replanned.setActions([other])
        XCTAssertTrue(replanned.update(observing: keyWorld(false)).isHeldByInertia)         // t=2
        XCTAssertTrue(replanned.update(observing: keyWorld(false)).isHeldByInertia)         // t=3
        let after = replanned.update(observing: keyWorld(false))                            // t=4
        XCTAssertEqual(events(after), ["-work:invalidated", "+otherWork"])
        XCTAssertEqual(after.search, .configurationChanged)

        // reconsider(): the search it asks for waits for the window too.
        var asked = Agent(goals: [high, low], actions: [work, doHigh], inertia: { _ in 3 })
        asked.update(observing: keyWorld(false))
        asked.reconsider()
        XCTAssertNil(asked.update(observing: keyWorld(false)).search)
        XCTAssertNil(asked.update(observing: keyWorld(false)).search)
        XCTAssertEqual(asked.update(observing: keyWorld(false)).search, .requested)

        // Removing the running goal: its action is cancelled when the window closes.
        var removed = Agent(goals: [low], actions: [work], inertia: { _ in 3 })
        removed.update(observing: keyWorld(false))
        removed.setGoals([])
        XCTAssertEqual(events(removed.update(observing: keyWorld(false))), [])
        XCTAssertEqual(events(removed.update(observing: keyWorld(false))), [])
        let gone = removed.update(observing: keyWorld(false))
        XCTAssertEqual(events(gone), ["-work:cancelled"])
        XCTAssertEqual(gone.status, .idle)
    }

    func testBanThatRunsOutDuringInertiaIsNoticedAfterwards() {
        var agent = Agent(
            goals: [goal("openUp", [(1, true)], priority: 10), goal("pass", [(2, true)], priority: 1)],
            actions: [key, open, loiter],
            policy: GOAPAgentPolicy(failureCooldown: 2),
            inertia: { $0.name == "loiter" ? 4 : 0 }
        )
        agent.update(observing: shut)                                                       // t=1
        agent.reportFailure(of: key)
        XCTAssertEqual(events(agent.update(observing: shut)), ["-key:failed", "+loiter"])   // t=2, ban until 4
        for _ in 3...5 { XCTAssertTrue(agent.update(observing: shut).isHeldByInertia) }

        let after = agent.update(observing: shut)                                           // t=6
        XCTAssertEqual(events(after), ["-loiter:preempted", "+key"])
        XCTAssertEqual(after.search, .banLifted)
    }

    // MARK: - Configuration changes wait for the next update

    func testNothingChangesUntilTheNextUpdate() {
        var agent = Agent(goals: [high, low], actions: [work, doHigh])
        agent.update(observing: keyWorld(false))

        agent.setGoals([high])
        agent.setActions([doHigh])
        agent.setStrategy(.maxUtility)
        agent.reconsider()
        agent.planner.maxNodes = 5

        XCTAssertEqual(agent.currentAction?.name, "work")
        XCTAssertEqual(agent.currentGoal?.name, "low")
        XCTAssertEqual(agent.status, .running)
        XCTAssertEqual(agent.plan?.actions.map(\.name), ["work"])

        let update = agent.update(observing: keyWorld(false))
        XCTAssertEqual(events(update), ["-work:cancelled"])
        XCTAssertEqual(update.status, .stuck)
    }

    // MARK: - Actions generated per state

    func testGeneratedActionsThatCarryTheirParameterInTheName() {
        typealias Move = BasicAction<RichWorldState>
        // From room n the only way on is to room n + 1.
        let moves: @Sendable (RichWorldState) -> [Move] = { state in
            guard case .integer(let room)? = state.values["room"], room < 3 else { return [] }
            return [Move(
                name: "goTo(\(room + 1))",
                preconditions: ["room": .equals(.integer(room))],
                effects: ["room": .set(.integer(room + 1))]
            )]
        }
        var agent = GOAPAgent(
            goals: [GOAPGoal<RichWorldState>(name: "arrive", conditions: ["room": .equals(3)])],
            actionsFor: moves
        )

        var log: [String] = []
        for room in 0...3 {
            log += events(agent.update(observing: RichWorldState(["room": .integer(room)])))
        }
        XCTAssertEqual(log, [
            "+goTo(1)", "-goTo(1):completed", "+goTo(2)", "-goTo(2):completed", "+goTo(3)", "-goTo(3):completed",
        ])
        XCTAssertEqual(agent.status, .idle)

        // A failed generated action is banned by the name it carried.
        agent.update(observing: RichWorldState(["room": 0]))
        agent.reportFailure(of: agent.currentAction!)
        XCTAssertEqual(agent.update(observing: RichWorldState(["room": 0])).status, .stuck)
        XCTAssertEqual(agent.diagnostics.bannedActions.map(\.name), ["goTo(1)"])
    }

    // MARK: - Describing an update

    func testUpdateDescribesItself() {
        var agent = Agent(goals: [high, low], actions: [work, doHigh])
        XCTAssertEqual(
            agent.update(observing: keyWorld(false)).description,
            "started work; running work for 'low'; goal changed; searched (firstUpdate)"
        )
        XCTAssertEqual(agent.update(observing: keyWorld(false)).description, "running work for 'low'")
        XCTAssertEqual(
            agent.update(observing: w([(0, true), (1, false), (2, false)])).description,
            "ended work (completed); stuck; goal changed; searched (goalReached)"
        )
    }
}
