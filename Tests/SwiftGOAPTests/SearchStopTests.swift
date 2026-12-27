import XCTest
@testable import SwiftGOAP

/// A planner can be told to stop: after a time, when a closure of the
/// caller's says so, or when the task it runs in is cancelled. It asks once
/// for every 64 states it expands, counted over the whole call.
///
/// Time is told here by a clock that goes forward one tick each time it is
/// read, so that what a search does with it is the same on every run. The
/// one test that uses the real clock says so.
final class SearchStopTests: XCTestCase {
    typealias Flat = BasicAction<BooleanWorldState>

    /// Counts how often it is asked, and answers "stop" from the `stopAt`th
    /// asking on.
    final class Asked: @unchecked Sendable {
        var times = 0
        var stopAt = Int.max
        func ask() -> Bool {
            times += 1
            return times >= stopAt
        }
    }

    /// A clock that is one tick later every time it is read.
    final class Ticking: @unchecked Sendable {
        var reads = 0
        func read() -> UInt64 {
            reads += 1
            return UInt64(reads - 1)
        }
    }

    // Ten switches, and a goal nothing delivers, so that every one of the
    // 1024 states is expanded. The eleventh fact is left unknown at the
    // start: a planner as it comes would rule the goal out without a search.
    private let switches = (0..<10).map {
        Flat(name: "switch\($0)", preconditions: .facts([($0, false)]), effects: .facts([($0, true)]))
    }
    private let dark = BooleanWorldState.facts((0..<10).map { ($0, false) })
    private let never = BooleanWorldState.facts([(10, true)])
    private var planner: GOAPPlanner<BooleanWorldState> { GOAPPlanner(checksReachability: false) }

    /// States expanded between two askings.
    private let every = GOAPSearchStop.interval

    // Two walks of 20 steps each, which can be taken in any order: facts
    // 0…20 are how far along the first, 30…50 how far along the second.
    // Every mix of so many steps of the one and so many of the other is a
    // state, so both walks to their ends are some four hundred states to
    // expand, and even one of them is two hundred.
    private let walk = (0..<20).map {
        Flat(name: "step\($0)", preconditions: .facts([($0, true)]), effects: .facts([($0 + 1, true)]))
    } + (0..<20).map {
        Flat(name: "pace\($0)", preconditions: .facts([(30 + $0, true)]), effects: .facts([(31 + $0, true)]))
    }
    private let home = BooleanWorldState.facts([(0, true), (30, true)])
    /// Three steps along the first walk: found well within one asking.
    private let near = BooleanWorldState.facts([(3, true)])
    /// The ends of both: several askings away.
    private let far = BooleanWorldState.facts([(20, true), (50, true)])

    // MARK: - A closure that says stop

    func testTheFixturesAreOfTheSizesTheTestsCountOn() {
        XCTAssertEqual(every, 64)
        let planner = GOAPPlanner<BooleanWorldState>()
        let short = planner.search(from: home, goal: near, actions: walk)
        XCTAssertEqual(short.plan?.count, 3)
        XCTAssertLessThan(short.statistics.expandedNodes, every)
        let long = planner.search(from: home, goal: far, actions: walk)
        XCTAssertEqual(long.plan?.count, 40)
        XCTAssertGreaterThan(long.statistics.expandedNodes, 3 * every)
    }

    func testANoIsAskedForOnceAtTheFirstStateAndThenEvery64() {
        let asked = Asked()
        var planner = self.planner
        planner.shouldStop = { asked.ask() }

        let report = planner.search(from: dark, goal: never, actions: switches)
        XCTAssertEqual(report.failure, .unreachable)
        XCTAssertEqual(report.statistics.expandedNodes, 1024)
        // Before the 1st state, and then before the 65th, the 129th, … the 961st.
        XCTAssertEqual(asked.times, 1024 / every)

        // The search is what it is without the asking.
        let plain = self.planner.search(from: dark, goal: never, actions: switches)
        XCTAssertEqual(report.statistics, plain.statistics)
        XCTAssertEqual(report.closest.states, plain.closest.states)
        XCTAssertEqual(report.inapplicableActions, plain.inapplicableActions)
    }

    func testAYesAtTheFirstStateStopsBeforeAnythingIsExpanded() {
        var planner = self.planner
        planner.shouldStop = { true }

        let report = planner.search(from: dark, goal: never, actions: switches)
        XCTAssertEqual(report.failure, .cancelled)
        XCTAssertEqual(report.statistics.expandedNodes, 0)
        XCTAssertEqual(report.statistics.reachedStates, 1)
        XCTAssertEqual(report.closest.states, [dark])
        XCTAssertNil(planner.plan(from: dark, goal: never, actions: switches))
        XCTAssertNil(planner.plan(from: home, goal: near, actions: walk))
        XCTAssertNil(planner.plan(from: home, goal: near, actionsFor: { _ in self.walk }))

        // A goal that holds already needs no search, and gets its empty plan.
        XCTAssertEqual(planner.plan(from: home, goal: home, actions: walk)?.isEmpty, true)
    }

    func testAYesLaterStopsTheSearchThereWithWhatItHadFound() {
        let asked = Asked()
        asked.stopAt = 4
        var planner = self.planner
        planner.shouldStop = { asked.ask() }

        let report = planner.search(from: dark, goal: never, actions: switches)
        XCTAssertEqual(report.failure, .cancelled)
        // Asked before the 1st, 65th, 129th and 193rd states: 192 were expanded.
        XCTAssertEqual(report.statistics.expandedNodes, 3 * every)
        XCTAssertGreaterThan(report.statistics.reachedStates, 3 * every)
        XCTAssertEqual(asked.times, 4)
        XCTAssertEqual(report.description.hasPrefix("no plan: cancelled; 192 expanded"), true, report.description)

        // Three steps are found before the second asking would come…
        asked.times = 0
        asked.stopAt = 2
        XCTAssertEqual(planner.plan(from: home, goal: near, actions: walk)?.count, 3)
        XCTAssertEqual(asked.times, 1)
        // …and both walks to their ends are cut off by it.
        asked.times = 0
        XCTAssertNil(planner.plan(from: home, goal: far, actions: walk))
        asked.times = 0
        let cut = planner.search(from: home, goal: far, actionsFor: { _ in self.walk })
        XCTAssertEqual(cut.failure, .cancelled)
        XCTAssertEqual(cut.statistics.expandedNodes, every)
        XCTAssertGreaterThan(cut.statistics.reachedStates, every)
    }

    // MARK: - A time to keep

    func testTheClockIsReadAtTheStartAndThenEvery64States() {
        let clock = Ticking()
        var planner = self.planner
        planner.setTimeBudget(1_000_000, clock: { clock.read() })

        let report = planner.search(from: dark, goal: never, actions: switches)
        XCTAssertEqual(report.failure, .unreachable)
        // Once for the deadline, and before the 65th, 129th, … 961st states.
        XCTAssertEqual(clock.reads, 1 + (1024 / every - 1))
    }

    func testASearchStopsWhenItsTimeIsUp() {
        let clock = Ticking()
        var planner = self.planner
        // Read at 0 for the deadline, which is then 3; the readings before
        // the 65th, 129th and 193rd states are 1, 2 and 3.
        planner.setTimeBudget(3, clock: { clock.read() })

        let report = planner.search(from: dark, goal: never, actions: switches)
        XCTAssertEqual(report.failure, .timeLimitReached)
        XCTAssertEqual(report.statistics.expandedNodes, 3 * every)
        XCTAssertEqual(clock.reads, 4)
        XCTAssertEqual(report.description.hasPrefix("no plan: time limit reached; 192 expanded"), true, report.description)
        XCTAssertNil(planner.plan(from: dark, goal: never, actions: switches))

        // One tick is time for three steps, found before the clock is read
        // again, and not for both walks.
        planner.setTimeBudget(1, clock: { clock.read() })
        clock.reads = 0
        XCTAssertEqual(planner.plan(from: home, goal: near, actions: walk)?.count, 3)
        XCTAssertEqual(clock.reads, 1)
        XCTAssertNil(planner.plan(from: home, goal: far, actions: walk))
        // Time enough finds both.
        planner.setTimeBudget(1_000, clock: { clock.read() })
        XCTAssertEqual(planner.plan(from: home, goal: far, actions: walk)?.count, 40)
        // No limit again.
        planner.setTimeBudget(nil, clock: { clock.read() })
        let before = clock.reads
        XCTAssertEqual(planner.search(from: dark, goal: never, actions: switches).failure, .unreachable)
        XCTAssertEqual(clock.reads, before)
    }

    func testNoTimeAtAllIsNoSearchAtAll() {
        let clock = Ticking()
        var planner = self.planner
        planner.setTimeBudget(0, clock: { clock.read() })

        let report = planner.search(from: home, goal: .facts([(1, true)]), actions: walk)
        XCTAssertEqual(report.failure, .timeLimitReached)
        XCTAssertEqual(report.statistics.expandedNodes, 0)
        XCTAssertEqual(clock.reads, 1)
        XCTAssertNil(planner.plan(from: home, goal: .facts([(1, true)]), actions: walk))
        XCTAssertEqual(planner.plan(from: home, goal: home, actions: walk)?.isEmpty, true)
    }

    func testABudgetTooLargeToAddToTheClockIsNoLimit() {
        var planner = self.planner
        planner.setTimeBudget(.max, clock: { 5 })
        XCTAssertEqual(planner.search(from: dark, goal: never, actions: switches).failure, .unreachable)
    }

    func testChoosingAmongGoalsHasOneAllowanceOfTimeForAllOfThem() {
        let clock = Ticking()
        var planner = GOAPPlanner<BooleanWorldState>()
        let goals = [
            GOAPGoal<BooleanWorldState>(name: "far", conditions: far, priority: 9),
            GOAPGoal<BooleanWorldState>(name: "near", conditions: near, priority: 5),
        ]
        // Time for the first goal's search.
        planner.setTimeBudget(1_000, clock: { clock.read() })
        XCTAssertEqual(planner.plan(from: home, goals: goals, actions: walk)?.goal.name, "far")

        // Time for neither: the first search is cut off, and the second,
        // a few states long, is not begun.
        planner.setTimeBudget(1, clock: { clock.read() })
        clock.reads = 0
        XCTAssertNil(planner.plan(from: home, goals: goals, actions: walk, selectingBy: .priority))
        XCTAssertEqual(clock.reads, 2, "the deadline and the one look that found it passed")
        XCTAssertNil(planner.plan(from: home, goals: goals, actions: walk, selectingBy: .maxUtility))
        // By itself the second goal is found before the clock is read again.
        XCTAssertEqual(planner.plan(from: home, goals: [goals[1]], actions: walk)?.plan.count, 3)
    }

    /// A call that chooses among goals and is stopped returns what it had
    /// settled on by then: a plan found earlier, or a goal that holds and
    /// needs no search. The flat call and the one for hierarchies agree.
    func testChoosingAmongGoalsKeepsWhatItFoundBeforeTheStop() {
        let clock = Ticking()
        var planner = GOAPPlanner<BooleanWorldState>()
        planner.setTimeBudget(1, clock: { clock.read() })
        let tasks: [Task40] = walk.map { .primitive($0) }

        // Under `.maxUtility` every goal is planned for. The near one, worth
        // more, comes first and is found; the far one is cut off.
        let byWorth = [
            GOAPGoal<BooleanWorldState>(name: "far", conditions: far, priority: 8),
            GOAPGoal<BooleanWorldState>(name: "near", conditions: near, priority: 9),
        ]
        XCTAssertEqual(planner.plan(from: home, goals: byWorth, actions: walk, selectingBy: .maxUtility)?.goal.name, "near")
        XCTAssertEqual(
            try? planner.planHierarchically(from: home, goals: byWorth, tasks: tasks, selectingBy: .maxUtility).get().goal.name,
            "near"
        )

        // A goal that holds already is found without a search, even after
        // the far one above it has used the time up.
        let held = [
            GOAPGoal<BooleanWorldState>(name: "far", conditions: far, priority: 9),
            GOAPGoal<BooleanWorldState>(name: "home", conditions: .facts([(0, true)]), priority: 1),
        ]
        for strategy in [GoalSelectionStrategy.priority, .maxUtility] {
            let flat = planner.plan(from: home, goals: held, actions: walk, selectingBy: strategy)
            XCTAssertEqual(flat?.goal.name, "home", "\(strategy)")
            XCTAssertEqual(flat?.plan.isEmpty, true, "\(strategy)")
            let levels = planner.planHierarchically(from: home, goals: held, tasks: tasks, selectingBy: strategy)
            XCTAssertEqual(try? levels.get().goal.name, "home", "\(strategy)")
        }

        // With nothing found and nothing holding, the stop is the answer.
        XCTAssertNil(planner.plan(from: home, goals: [held[0]], actions: walk))
        XCTAssertEqual(
            planner.planHierarchically(from: home, goals: [held[0]], tasks: tasks).failureValue,
            .timeLimitReached(subPlanner: nil, depth: 0)
        )
    }

    @available(macOS 13.0, iOS 16.0, tvOS 16.0, watchOS 9.0, *)
    func testATimeBudgetByTheRealClockStopsALongSearchSoon() {
        // Twenty-four switches: sixteen million states, far more than there is time for.
        let many = (0..<24).map {
            Flat(name: "switch\($0)", preconditions: .facts([($0, false)]), effects: .facts([($0, true)]))
        }
        let start = BooleanWorldState.facts((0..<24).map { ($0, false) })
        var planner = GOAPPlanner<BooleanWorldState>(maxNodes: .max, checksReachability: false)
        XCTAssertNil(planner.timeBudget)
        planner.timeBudget = .milliseconds(20)
        XCTAssertEqual(planner.timeBudget, .milliseconds(20))

        let began = ContinuousClock.now
        let report = planner.search(from: start, goal: .facts([(30, true)]), actions: many)
        let took = ContinuousClock.now - began
        XCTAssertEqual(report.failure, .timeLimitReached)
        XCTAssertGreaterThan(report.statistics.expandedNodes, every)
        XCTAssertGreaterThanOrEqual(took, .milliseconds(20))
        // Generous: a loaded machine, a debug build, and the memory to give back.
        XCTAssertLessThan(took, .seconds(5))

        planner.timeBudget = .seconds(2) + .microseconds(3)
        XCTAssertEqual(planner.timeBudget, .nanoseconds(2_000_003_000))
        XCTAssertEqual(planner.timeBudgetTicks, 2_000_003_000)
        // A time too long to count in nanoseconds is as long as can be
        // counted, and a time that is not positive is none.
        planner.timeBudget = .seconds(9_223_372_036) + .milliseconds(900)
        XCTAssertEqual(planner.timeBudgetTicks, UInt64(Int64.max))
        planner.timeBudget = .seconds(Int64.max)
        XCTAssertEqual(planner.timeBudgetTicks, UInt64(Int64.max))
        for none in [Duration.zero, .milliseconds(-5), .seconds(-10_000_000_000), .seconds(Int64.min)] {
            planner.timeBudget = none
            XCTAssertEqual(planner.timeBudgetTicks, 0, "\(none)")
            XCTAssertNil(planner.plan(from: self.home, goal: self.near, actions: self.walk), "\(none)")
        }
        planner.timeBudget = nil
        XCTAssertNil(planner.timeBudget)
        XCTAssertEqual(planner.plan(from: self.home, goal: self.far, actions: self.walk)?.count, 40)
        // A budget set with a clock of one's own reads back in nanoseconds.
        planner.setTimeBudget(1_500, clock: { 0 })
        XCTAssertEqual(planner.timeBudget, .nanoseconds(1_500))
    }

    // MARK: - A task that is cancelled

    func testAPlannerThatWatchesItsTaskStopsWhenTheTaskIsCancelled() async {
        let switches = self.switches
        let dark = self.dark
        let never = self.never

        var watching = GOAPPlanner<BooleanWorldState>(checksReachability: false)
        watching.stopsWhenTaskIsCancelled = true
        let stopped = Task { [watching] in
            // Cancelled from within, so that it is cancelled for certain by
            // the time the search looks.
            withUnsafeCurrentTask { $0?.cancel() }
            return watching.search(from: dark, goal: never, actions: switches)
        }
        let report = await stopped.value
        XCTAssertEqual(report.failure, .cancelled)
        XCTAssertEqual(report.statistics.expandedNodes, 0)

        // A planner that was not told to watch searches on.
        let heedless = GOAPPlanner<BooleanWorldState>(checksReachability: false)
        let finished = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return heedless.search(from: dark, goal: never, actions: switches)
        }
        let whole = await finished.value
        XCTAssertEqual(whole.failure, .unreachable)
        XCTAssertEqual(whole.statistics.expandedNodes, 1024)

        // And one that watches, in a task nobody cancels, as well.
        let undisturbed = Task { [watching] in watching.search(from: dark, goal: never, actions: switches) }
        let all = await undisturbed.value
        XCTAssertEqual(all.failure, .unreachable)
    }

    func testOutsideAnyTaskThereIsNothingToWatch() {
        var planner = self.planner
        planner.stopsWhenTaskIsCancelled = true
        XCTAssertEqual(planner.search(from: dark, goal: never, actions: switches).statistics.expandedNodes, 1024)
    }

    // MARK: - Hierarchies

    typealias Task40 = GOAPTask<Flat>
    typealias Cache = GOAPSubPlanCache<Flat>

    // `hike` takes both walks; `knock`, one step at the top level, has to
    // come first, and fact 60 says that it has.
    private var hike: GOAPSubPlanner<Flat> {
        GOAPSubPlanner(
            name: "hike", preconditions: .facts([(60, true)]), effects: .facts([(20, true), (50, true)]),
            children: walk.map { .primitive($0) }
        )
    }
    private var errand: [Task40] {
        [
            .primitive(Flat(name: "knock", preconditions: .facts([(0, true)]), effects: .facts([(60, true)]))),
            .subPlanner(hike),
        ]
    }

    func testAHierarchySaysWhichSearchWasStopped() {
        let asked = Asked()
        var planner = GOAPPlanner<BooleanWorldState>()
        planner.shouldStop = { asked.ask() }

        // At the first state of all: the top level.
        asked.stopAt = 1
        XCTAssertEqual(
            planner.planHierarchically(from: home, goal: far, tasks: errand).failureValue,
            .cancelled(subPlanner: nil, depth: 0)
        )
        // At the second asking, 64 states on: the top level took a few of
        // those, so the hike's own search is the one cut off.
        asked.times = 0
        asked.stopAt = 2
        XCTAssertEqual(
            planner.planHierarchically(from: home, goal: far, tasks: errand).failureValue,
            .cancelled(subPlanner: "hike", depth: 1)
        )
        // Never: the whole of it.
        asked.times = 0
        asked.stopAt = .max
        XCTAssertEqual(try? planner.planHierarchically(from: home, goal: far, tasks: errand).get().flattened.count, 41)

        // The same by the clock.
        let clock = Ticking()
        var timed = GOAPPlanner<BooleanWorldState>()
        timed.setTimeBudget(1, clock: { clock.read() })
        XCTAssertEqual(
            timed.planHierarchically(from: home, goal: far, tasks: errand).failureValue,
            .timeLimitReached(subPlanner: "hike", depth: 1)
        )
        timed.setTimeBudget(0, clock: { clock.read() })
        XCTAssertEqual(
            timed.planHierarchically(from: home, goal: far, tasks: errand).failureValue,
            .timeLimitReached(subPlanner: nil, depth: 0)
        )
    }

    func testACallThatWasStoppedLeavesNothingInTheCacheToMislead() {
        let asked = Asked()
        var planner = GOAPPlanner<BooleanWorldState>()
        planner.shouldStop = { asked.ask() }
        var cache = Cache()

        asked.stopAt = 2
        let stopped = planner.planHierarchically(from: home, goal: far, tasks: errand, recovery: .replan(maxAttempts: 2), cache: &cache)
        XCTAssertEqual(stopped.failureValue, .cancelled(subPlanner: "hike", depth: 1))
        XCTAssertEqual(cache.count, 0, "the hike that was cut off is not remembered as one that cannot be made")

        // With time to finish, the plan is found, and remembered.
        asked.times = 0
        asked.stopAt = .max
        let whole = planner.planHierarchically(from: home, goal: far, tasks: errand, recovery: .replan(maxAttempts: 2), cache: &cache)
        XCTAssertEqual(try? whole.get().flattened.count, 41)
        XCTAssertEqual(cache.count, 1)
        XCTAssertEqual(cache.statistics.negativeHits, 0)

        // Stopped again at the same place: the hike now comes from the cache
        // and is not searched for, so there is nothing to stop.
        asked.times = 0
        asked.stopAt = 2
        let again = planner.planHierarchically(from: home, goal: far, tasks: errand, recovery: .replan(maxAttempts: 2), cache: &cache)
        XCTAssertEqual(try? again.get().flattened.count, 41)
        XCTAssertEqual(cache.statistics.hits, 1)
    }

    /// A sub-planner fails for good, and the search for another way round it
    /// is the one that is stopped. What is known then is not that there is no
    /// other way, but that the looking was cut short.
    func testARecoverySearchThatIsStoppedReportsTheStopAndNotTheFailureItWasRecoveringFrom() {
        final class Flag: @unchecked Sendable { var raised = false }
        let flag = Flag()
        // Promises both walks for the price of one step, before either is
        // begun, and has no way of delivering: asked for its children, it
        // has none — and by then the planner has been told to stop.
        let shortcut = GOAPSubPlanner<Flat>(
            name: "shortcut", preconditions: .facts([(1, false), (31, false)]),
            effects: .facts([(20, true), (50, true)]),
            childrenFor: { _ in
                flag.raised = true
                return []
            },
            subGoal: { _ in .facts([(20, true), (50, true)]) }
        )
        let tasks: [Task40] = [.subPlanner(shortcut)] + walk.map { .primitive($0) }
        var planner = GOAPPlanner<BooleanWorldState>()

        // Left to itself, recovery walks the long way.
        let walked = planner.planHierarchically(from: home, goal: far, tasks: tasks, recovery: .replan(maxAttempts: 1))
        XCTAssertEqual(try? walked.get().flattened.count, 40)
        XCTAssertEqual(
            planner.planHierarchically(from: home, goal: far, tasks: tasks).failureValue,
            .refinementFailed(subPlanner: "shortcut", depth: 1)
        )

        // Stopped during the walk round.
        flag.raised = false
        planner.shouldStop = { flag.raised }
        var cache = Cache()
        let stopped = planner.planHierarchically(
            from: home, goal: far, tasks: tasks, recovery: .replan(maxAttempts: 1), cache: &cache
        )
        XCTAssertEqual(stopped.failureValue, .cancelled(subPlanner: nil, depth: 0))
        // That the shortcut leads nowhere was found out before the stop, and
        // is worth keeping.
        XCTAssertEqual(cache.count, 1)
    }

    func testChoosingAmongGoalsInAHierarchyReportsTheStopAndNotAnEarlierFailure() {
        let asked = Asked()
        var planner = GOAPPlanner<BooleanWorldState>()
        planner.shouldStop = { asked.ask() }
        let goals = [
            // Nothing leads here: a failure that is an answer.
            GOAPGoal<BooleanWorldState>(name: "nowhere", conditions: .facts([(62, true)]), priority: 9),
            GOAPGoal<BooleanWorldState>(name: "far", conditions: far, priority: 5),
        ]
        asked.stopAt = 2
        XCTAssertEqual(
            planner.planHierarchically(from: home, goals: goals, tasks: errand).failureValue,
            .cancelled(subPlanner: "hike", depth: 1)
        )
        asked.times = 0
        asked.stopAt = .max
        XCTAssertEqual(try? planner.planHierarchically(from: home, goals: goals, tasks: errand).get().goal.name, "far")
    }

    // MARK: - The agent

    typealias Agent = GOAPAgent<Flat>

    private let reachFar = GOAPGoal<BooleanWorldState>(name: "far", conditions: .facts([(20, true), (50, true)]), priority: 9)
    private let reachNear = GOAPGoal<BooleanWorldState>(name: "near", conditions: .facts([(3, true)]), priority: 5)

    func testASearchThatRanOutOfTimeStandsLikeAnyFailedSearch() {
        let clock = Ticking()
        var planner = GOAPPlanner<BooleanWorldState>()
        planner.setTimeBudget(1, clock: { clock.read() })
        var agent = Agent(goals: [reachFar], actions: walk, planner: planner)

        XCTAssertEqual(agent.update(observing: home).status, .stuck)
        XCTAssertEqual(agent.diagnostics.unplannableGoals.map(\.goal), ["far"])
        XCTAssertEqual(agent.diagnostics.unplannableGoals[0].report.failure, .timeLimitReached)
        XCTAssertEqual(agent.diagnostics.unplannableGoals[0].report.statistics.expandedNodes, every)
        XCTAssertEqual(agent.diagnostics.searchCount, 1)
        XCTAssertTrue(agent.diagnostics.bannedActions.isEmpty)

        // The same world asked the same question with the same time: not asked.
        XCTAssertEqual(agent.update(observing: home).status, .stuck)
        XCTAssertEqual(agent.diagnostics.searchCount, 1)
        XCTAssertEqual(agent.description, "stuck: no plan for far")

        // A world that moved is asked about again — here, one nearer the goal.
        let nearer = BooleanWorldState.facts([(20, true), (47, true)])
        XCTAssertEqual(agent.update(observing: nearer).current?.name, "pace17")
        XCTAssertEqual(agent.diagnostics.searchCount, 2)
    }

    func testAnUpdateHasOneAllowanceOfTimeAndWhatItDidNotGetToComesNext() {
        let clock = Ticking()
        var planner = GOAPPlanner<BooleanWorldState>()
        planner.setTimeBudget(1, clock: { clock.read() })
        var agent = Agent(goals: [reachFar, reachNear], actions: walk, planner: planner)

        // The far goal uses the update's time up. The near one, three steps
        // away, is not begun: it would be on top of a time already spent.
        let first = agent.update(observing: home)
        XCTAssertEqual(first.status, .stuck)
        XCTAssertEqual(agent.diagnostics.searchCount, 1)
        XCTAssertEqual(agent.diagnostics.unplannableGoals.map(\.goal), ["far", "near"])
        XCTAssertEqual(agent.diagnostics.unplannableGoals[1].report.failure, .timeLimitReached)
        XCTAssertEqual(agent.diagnostics.unplannableGoals[1].report.statistics.expandedNodes, 0)
        XCTAssertEqual(agent.diagnostics.lastSearch?.statistics.expandedNodes, every, "the search that ran")

        // The next update, in the same world: the far goal's answer stands,
        // and the near one has the whole of the time.
        let second = agent.update(observing: home)
        XCTAssertEqual(second.status, .running)
        XCTAssertEqual(second.goal?.name, "near")
        XCTAssertEqual(second.current?.name, "step0")
        XCTAssertEqual(agent.diagnostics.searchCount, 2)
        XCTAssertEqual(agent.diagnostics.unplannableGoals.map(\.goal), ["far"])
    }

    func testASearchThatWasCancelledIsAskedAgainAtTheNextUpdate() {
        let asked = Asked()
        var planner = GOAPPlanner<BooleanWorldState>()
        planner.shouldStop = { asked.ask() }
        var agent = Agent(goals: [reachFar], actions: walk, planner: planner)

        asked.stopAt = 1
        let first = agent.update(observing: home)
        XCTAssertEqual(first.status, .stuck)
        XCTAssertEqual(agent.diagnostics.unplannableGoals.map(\.goal), ["far"])
        XCTAssertEqual(agent.diagnostics.unplannableGoals[0].report.failure, .cancelled)
        XCTAssertTrue(agent.diagnostics.bannedActions.isEmpty)

        // Nothing moved, and nobody says stop any more: it is asked again.
        asked.stopAt = .max
        let second = agent.update(observing: home)
        XCTAssertEqual(second.status, .running)
        XCTAssertEqual(second.current?.name, "step0")
        XCTAssertEqual(agent.diagnostics.searchCount, 2)
        XCTAssertTrue(agent.diagnostics.unplannableGoals.isEmpty)

        // The same with actions from a closure.
        let steps = walk
        var generated = Agent(goals: [reachFar], actionsFor: { _ in steps }, planner: planner)
        asked.times = 0
        asked.stopAt = 2
        XCTAssertEqual(generated.update(observing: home).status, .stuck)
        XCTAssertEqual(generated.diagnostics.lastSearch?.failure, .cancelled)
        asked.stopAt = .max
        XCTAssertEqual(generated.update(observing: home).current?.name, "step0")
    }

    func testAPlanInHandIsKeptWhenALookAtAnotherGoalIsStopped() {
        let clock = Ticking()
        var planner = GOAPPlanner<BooleanWorldState>()
        var agent = Agent(goals: [reachNear], actions: walk, planner: planner)
        XCTAssertEqual(agent.update(observing: home).current?.name, "step0")

        // A goal worth more arrives, and with it a planner short of time.
        planner.setTimeBudget(1, clock: { clock.read() })
        agent.planner = planner
        agent.setGoals([reachFar, reachNear])
        let searches = agent.diagnostics.searchCount
        let update = agent.update(observing: home)
        XCTAssertEqual(update.status, .running)
        XCTAssertEqual(update.goal?.name, "near")
        // The far goal was looked at, and the look was what ran out of time.
        XCTAssertEqual(agent.diagnostics.searchCount, searches + 1)
        XCTAssertEqual(agent.diagnostics.lastSearch?.failure, .timeLimitReached)
        XCTAssertEqual(agent.diagnostics.lastSearch?.statistics.expandedNodes, every)
    }

    /// A search that got only what an earlier search of the same update left
    /// of the time has not been given its chance, and is not held against
    /// its goal: the goal is asked about first at the next update.
    func testASearchCutOffOnWhatWasLeftOfTheTimeIsNotRemembered() {
        let clock = Ticking()
        var planner = GOAPPlanner<BooleanWorldState>(checksReachability: false)
        // Both walks to their ends, and a fact nothing sets: every one of
        // the 441 states is searched, which takes most of the time there is.
        let hopeless = GOAPGoal<BooleanWorldState>(
            name: "hopeless", conditions: .facts([(20, true), (50, true), (61, true)]), priority: 9
        )
        // By itself the far goal is found in six readings of the clock.
        planner.setTimeBudget(8, clock: { clock.read() })
        XCTAssertNotNil(planner.plan(from: home, goal: far, actions: walk))

        var agent = Agent(goals: [hopeless, reachFar], actions: walk, planner: planner)
        let first = agent.update(observing: home)
        XCTAssertEqual(first.status, .stuck)
        XCTAssertEqual(agent.diagnostics.searchCount, 2)
        let failures = agent.diagnostics.unplannableGoals
        XCTAssertEqual(failures.map(\.goal), ["hopeless", "far"])
        XCTAssertEqual(failures[0].report.failure, .unreachable)
        XCTAssertEqual(failures[1].report.failure, .timeLimitReached)
        XCTAssertGreaterThan(failures[1].report.statistics.expandedNodes, 0)

        // Nothing moved. The hopeless goal's answer stands; the far one has
        // the whole of the time now, and it is enough.
        let second = agent.update(observing: home)
        XCTAssertEqual(second.status, .running)
        XCTAssertEqual(second.goal?.name, "far")
        XCTAssertEqual(agent.diagnostics.searchCount, 3)
    }

    /// A goal too hard for the time does not take every update's time from
    /// the goals after it, even in a world that gives the agent a reason to
    /// ask again at every update.
    func testAGoalTooHardForTheTimeDoesNotStarveTheGoalsAfterIt() {
        let clock = Ticking()
        var planner = GOAPPlanner<BooleanWorldState>()
        planner.setTimeBudget(1, clock: { clock.read() })
        var agent = Agent(goals: [reachFar, reachNear], actions: walk, planner: planner)

        // Fact 62 is nobody's business and changes at every update.
        func world(_ update: Int) -> BooleanWorldState {
            BooleanWorldState.facts([(0, true), (30, true), (62, update % 2 == 0)])
        }
        XCTAssertEqual(agent.update(observing: world(1)).status, .stuck)
        let second = agent.update(observing: world(2))
        XCTAssertEqual(second.status, .running)
        XCTAssertEqual(second.goal?.name, "near")
        // The far goal is asked about again from time to time, as the world
        // goes on moving, and the near one is carried on with throughout.
        for update in 3...12 {
            let later = agent.update(observing: world(update))
            XCTAssertEqual(later.status, .running, "update \(update)")
            XCTAssertEqual(later.goal?.name, "near", "update \(update)")
        }
        XCTAssertGreaterThan(agent.diagnostics.searchCount, 3, "the far goal goes on being asked about")
        XCTAssertTrue(agent.diagnostics.bannedActions.isEmpty)
    }

    func testAStopFromOutsideAtEveryUpdateDoesNotStarveTheGoalsAfterTheFirstEither() {
        // Says stop the second time it is asked in each update: in the
        // middle of the far goal's search, as a frame that is over would.
        let asked = Asked()
        asked.stopAt = 2
        var planner = GOAPPlanner<BooleanWorldState>()
        planner.shouldStop = { asked.ask() }
        var agent = Agent(goals: [reachFar, reachNear], actions: walk, planner: planner)

        XCTAssertEqual(agent.update(observing: home).status, .stuck)
        XCTAssertEqual(agent.diagnostics.unplannableGoals.map(\.goal), ["far", "near"])
        asked.times = 0
        let second = agent.update(observing: home)
        XCTAssertEqual(second.status, .running)
        XCTAssertEqual(second.goal?.name, "near")
        for update in 3...8 {
            asked.times = 0
            XCTAssertEqual(agent.update(observing: home).goal?.name, "near", "update \(update)")
        }
    }

    /// Three goals, two of them too hard: each of the hard ones has its
    /// turn, and the third is reached.
    func testEveryGoalGetsItsTurnWhenSeveralAreTooHard() {
        let clock = Ticking()
        var planner = GOAPPlanner<BooleanWorldState>()
        planner.setTimeBudget(1, clock: { clock.read() })
        let alsoFar = GOAPGoal<BooleanWorldState>(name: "also far", conditions: .facts([(19, true), (50, true)]), priority: 8)
        var agent = Agent(goals: [reachFar, alsoFar, reachNear], actions: walk, planner: planner)

        XCTAssertEqual(agent.update(observing: home).status, .stuck)      // far has its turn
        XCTAssertEqual(agent.update(observing: home).status, .stuck)      // also far has its
        let third = agent.update(observing: home)                         // and near is reached
        XCTAssertEqual(third.status, .running)
        XCTAssertEqual(third.goal?.name, "near")
        XCTAssertEqual(agent.diagnostics.searchCount, 3)
    }

    func testMoreTimeWakesAnAgentThatHadRunOutOfIt() {
        let clock = Ticking()
        var planner = GOAPPlanner<BooleanWorldState>()
        planner.setTimeBudget(1, clock: { clock.read() })
        var agent = Agent(goals: [reachFar], actions: walk, planner: planner)
        XCTAssertEqual(agent.update(observing: home).status, .stuck)
        XCTAssertEqual(agent.update(observing: home).status, .stuck)
        XCTAssertEqual(agent.diagnostics.searchCount, 1)

        // Less time changes nothing: what failed with more fails with less.
        planner.setTimeBudget(0, clock: { clock.read() })
        agent.planner = planner
        XCTAssertEqual(agent.update(observing: home).status, .stuck)
        XCTAssertEqual(agent.diagnostics.searchCount, 1)

        // More time is a reason to ask again.
        planner.setTimeBudget(1_000_000, clock: { clock.read() })
        agent.planner = planner
        let woken = agent.update(observing: home)
        XCTAssertEqual(woken.status, .running)
        XCTAssertEqual(woken.goal?.name, "far")
        XCTAssertEqual(agent.diagnostics.searchCount, 2)

        // A search that was told to stop is not remembered at all, so a
        // planner that no longer says stop needs no announcing.
        var stopped = GOAPPlanner<BooleanWorldState>()
        stopped.shouldStop = { true }
        var other = Agent(goals: [reachNear], actions: walk, planner: stopped)
        XCTAssertEqual(other.update(observing: home).status, .stuck)
        other.planner = GOAPPlanner<BooleanWorldState>()
        XCTAssertEqual(other.update(observing: home).status, .running)
        // No time limit at all is more time than any.
        planner.setTimeBudget(1, clock: { clock.read() })
        var limited = Agent(goals: [reachFar], actions: walk, planner: planner)
        XCTAssertEqual(limited.update(observing: home).status, .stuck)
        limited.planner = GOAPPlanner<BooleanWorldState>()
        XCTAssertEqual(limited.update(observing: home).status, .running)
    }
}

private extension Result {
    var failureValue: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
