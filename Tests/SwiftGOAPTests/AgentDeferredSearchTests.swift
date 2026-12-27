import Foundation
import XCTest
@testable import SwiftGOAP

/// An agent whose updates leave the searching to somebody else
/// (`update(observing:elapsed:searching:)`), by itself and with a
/// `GOAPPlanScheduler` doing the searching.
final class AgentDeferredSearchTests: XCTestCase {
    typealias Flat = BasicAction<BooleanWorldState>
    typealias Agent = GOAPAgent<Flat>
    typealias Shared = PlanSchedulerTests.Shared

    static func facts(_ values: [Int: Bool]) -> BooleanWorldState { PlanSchedulerTests.facts(values) }

    /// An axe (0), wood (1), a fire (2), and a tune whistled (3).
    static let actions: [Flat] = PlanSchedulerTests.camp + [
        Flat(name: "whistle", cost: 1, preconditions: facts([:]), effects: facts([3: true])),
    ]
    static let cold = facts([0: false, 1: false, 2: false, 3: false])
    static let warm = GOAPGoal<BooleanWorldState>(name: "warm", conditions: facts([2: true]), priority: 20)
    static let calm = GOAPGoal<BooleanWorldState>(name: "calm", conditions: facts([3: true]), priority: 5)

    // MARK: - The update that does not search

    func testAnUpdateThatDoesNotSearchLeavesItsGoalWithoutAnAnswer() {
        var agent = Agent(goals: [Self.warm], actions: Self.actions)
        XCTAssertFalse(agent.hasUnansweredSearches)

        let update = agent.update(observing: Self.cold, searching: false)
        XCTAssertEqual(update.status, .stuck)
        XCTAssertNil(update.current)
        XCTAssertNil(update.started)
        XCTAssertNil(update.goal)
        XCTAssertNil(update.search, "nothing was searched")
        XCTAssertTrue(agent.hasUnansweredSearches)
        XCTAssertEqual(agent.diagnostics.searchCount, 0)
        XCTAssertNil(agent.diagnostics.lastSearch)
        XCTAssertEqual(agent.diagnostics.unplannableGoals.map(\.goal), ["warm"])
        XCTAssertEqual(agent.diagnostics.unplannableGoals.first?.report.failure, .cancelled)
        XCTAssertEqual(agent.diagnostics.unplannableGoals.first?.report.statistics.expandedNodes, 0)

        // Asked again the same way, it says the same.
        let again = agent.update(observing: Self.cold, searching: false)
        XCTAssertEqual(again.status, .stuck)
        XCTAssertTrue(agent.hasUnansweredSearches)
        XCTAssertEqual(agent.diagnostics.searchCount, 0)
    }

    func testTheNextUpdateThatMaySearchRunsWhatWasLeft() {
        var agent = Agent(goals: [Self.warm], actions: Self.actions)
        agent.update(observing: Self.cold, elapsed: 3, searching: false)

        let update = agent.update(observing: Self.cold, elapsed: 0)
        XCTAssertEqual(update.status, .running)
        XCTAssertEqual(update.started?.name, "getAxe")
        XCTAssertEqual(update.goal?.name, "warm")
        XCTAssertNotNil(update.search)
        XCTAssertFalse(agent.hasUnansweredSearches)
        XCTAssertEqual(agent.diagnostics.searchCount, 1)
        XCTAssertEqual(agent.plan?.actions.map(\.name), ["getAxe", "chop", "light"])
        XCTAssertEqual(agent.time, 3, "the time was counted once")
    }

    func testAPlanIsFollowedToItsEndWithoutASearch() {
        var agent = Agent(goals: [Self.warm], actions: Self.actions)
        var world = Self.cold
        agent.update(observing: world)
        var done: [String] = []
        for _ in 0..<5 {
            let update = agent.update(observing: world, searching: false)
            XCTAssertFalse(agent.hasUnansweredSearches)
            guard let current = update.current else { break }
            done.append(current.name)
            world = world.applying(current.effects)
        }
        XCTAssertEqual(done, ["getAxe", "chop", "light"])
        XCTAssertEqual(agent.status, .idle)
        XCTAssertEqual(agent.diagnostics.searchCount, 1, "the plan was made once and never looked for again")
    }

    func testAnAgentWithAPlanKeepsItWhileAGoalThatMightTakeOverGoesUnasked() {
        var agent = Agent(goals: [Self.calm], actions: Self.actions)
        XCTAssertEqual(agent.update(observing: Self.cold).current?.name, "whistle")

        // A goal that matters more appears. Whether it has a plan is not
        // known without a search, so the agent goes on whistling.
        agent.setGoals([Self.warm, Self.calm])
        let meanwhile = agent.update(observing: Self.cold, searching: false)
        XCTAssertEqual(meanwhile.status, .running)
        XCTAssertEqual(meanwhile.current?.name, "whistle")
        XCTAssertEqual(meanwhile.goal?.name, "calm")
        XCTAssertNil(meanwhile.ended)
        XCTAssertFalse(meanwhile.goalChanged)
        XCTAssertTrue(agent.hasUnansweredSearches)
        XCTAssertEqual(agent.diagnostics.searchCount, 1)

        let answered = agent.update(observing: Self.cold, elapsed: 0)
        XCTAssertEqual(answered.ended?.reason, .preempted)
        XCTAssertEqual(answered.ended?.action.name, "whistle")
        XCTAssertEqual(answered.started?.name, "getAxe")
        XCTAssertEqual(answered.goal?.name, "warm")
        XCTAssertFalse(agent.hasUnansweredSearches)
    }

    func testNoGoalIsTakenUpInPlaceOfOneThatWentUnasked() {
        // By utility: warm is worth 20 less the 6 its plan costs, calm 5 less 1.
        let policy = GOAPAgentPolicy(failureCooldown: 0)
        var agent = Agent(goals: [Self.warm, Self.calm], actions: Self.actions, strategy: .maxUtility, policy: policy)
        let first = agent.update(observing: Self.cold)
        XCTAssertEqual(first.goal?.name, "warm")
        XCTAssertEqual(agent.diagnostics.searchCount, 2, "both goals were planned for")

        // The axe slips. What the agent knew about `warm` is gone with it;
        // what it knows about `calm` still stands. An update that may not
        // search could take `calm` up from memory — and would be dropping
        // it a moment later, when `warm` turns out to have a plan after all.
        agent.reportFailure(of: first.current!)
        let meanwhile = agent.update(observing: Self.cold, searching: false)
        XCTAssertEqual(meanwhile.ended?.reason, .failed)
        XCTAssertEqual(meanwhile.status, .stuck)
        XCTAssertNil(meanwhile.current)
        XCTAssertNil(meanwhile.goal)
        XCTAssertTrue(agent.hasUnansweredSearches)
        XCTAssertEqual(agent.diagnostics.unplannableGoals.map(\.goal), ["warm"])

        let answered = agent.update(observing: Self.cold, elapsed: 0)
        XCTAssertEqual(answered.goal?.name, "warm")
        XCTAssertEqual(answered.started?.name, "getAxe")

        // By priority the same: nothing below a goal that went unasked.
        var ranked = Agent(goals: [Self.warm, Self.calm], actions: Self.actions, policy: policy)
        ranked.update(observing: Self.cold, searching: false)
        XCTAssertEqual(ranked.status, .stuck)
        XCTAssertEqual(ranked.diagnostics.unplannableGoals.map(\.goal), ["warm"], "and nothing below it is asked about")
    }

    func testAGoalTheFactsRuleOutIsTurnedAwayWithoutWaiting() {
        // Nothing gives fact 7. Knowing that takes no search, so the goal
        // below it is taken up at once, from memory or not at all.
        let never = GOAPGoal<BooleanWorldState>(name: "never", conditions: Self.facts([7: true]), priority: 50)
        var agent = Agent(goals: [never], actions: Self.actions)
        let update = agent.update(observing: Self.cold, searching: false)
        XCTAssertEqual(update.status, .stuck)
        XCTAssertFalse(agent.hasUnansweredSearches, "that was an answer")
        XCTAssertEqual(agent.diagnostics.unplannableGoals.first?.report.failure, .unreachable)
        XCTAssertEqual(agent.diagnostics.searchCount, 1, "counted as it is in any update")

        // An agent whose actions come from a closure cannot be told so
        // beforehand, and waits.
        let actions = Self.actions
        var generated = Agent(goals: [never], actionsFor: { _ in actions })
        generated.update(observing: Self.cold, searching: false)
        XCTAssertTrue(generated.hasUnansweredSearches)
    }

    func testAnActionWhosePlanIsOverEndsAtOnceAndBeginsAgainIfThePlanThatComesBackStartsWithIt() {
        // A door (0), being inside (1), being tired (2).
        let actions = [
            Flat(name: "open", cost: 1, preconditions: Self.facts([:]), effects: Self.facts([0: true])),
            Flat(name: "enter", cost: 1, preconditions: Self.facts([0: true, 2: false]), effects: Self.facts([1: true])),
            Flat(name: "rest", cost: 1, preconditions: Self.facts([0: true]), effects: Self.facts([2: false])),
        ]
        let inside = GOAPGoal<BooleanWorldState>(name: "inside", conditions: Self.facts([1: true]))
        let fresh = Self.facts([0: false, 1: false, 2: false])
        let tired = Self.facts([0: false, 1: false, 2: true])

        // Tiredness sets in while the door is being opened: no part of
        // "open, enter" leads inside any more. The plan that does begins
        // with opening the door all the same.
        var whole = Agent(goals: [inside], actions: actions)
        XCTAssertEqual(whole.update(observing: fresh).current?.name, "open")
        let carriedOn = whole.update(observing: tired)
        XCTAssertNil(carriedOn.ended, "an agent that searches at once never lets go of the door")
        XCTAssertEqual(whole.plan?.actions.map(\.name), ["open", "rest", "enter"])

        // One that may not search cannot know that. It lets go, and takes
        // hold again when the answer comes.
        var split = Agent(goals: [inside], actions: actions)
        split.update(observing: fresh)
        let meanwhile = split.update(observing: tired, searching: false)
        XCTAssertEqual(meanwhile.ended?.reason, .invalidated)
        XCTAssertEqual(meanwhile.ended?.action.name, "open")
        XCTAssertNil(meanwhile.current)
        XCTAssertTrue(split.hasUnansweredSearches)
        let answered = split.update(observing: tired, elapsed: 0)
        XCTAssertEqual(answered.started?.name, "open")
        XCTAssertEqual(split.plan?.actions.map(\.name), ["open", "rest", "enter"])
    }

    func testAnUpdateHeldByInertiaOrStoppedByThePlannerSaysWhetherItLeftASearch() {
        var held = Agent(goals: [Self.calm], actions: Self.actions, inertia: { _ in 10 })
        held.update(observing: Self.cold)
        held.setGoals([Self.warm, Self.calm])
        let update = held.update(observing: Self.cold, searching: false)
        XCTAssertTrue(update.isHeldByInertia)
        XCTAssertFalse(held.hasUnansweredSearches, "it wanted none")

        // The planner told to stop leaves a search unanswered as well.
        var planner = GOAPPlanner<BooleanWorldState>()
        planner.shouldStop = { true }
        var stopped = Agent(goals: [Self.warm], actions: Self.actions, planner: planner)
        stopped.update(observing: Self.cold)
        XCTAssertTrue(stopped.hasUnansweredSearches)
        stopped.planner.shouldStop = nil
        stopped.update(observing: Self.cold, elapsed: 0)
        XCTAssertFalse(stopped.hasUnansweredSearches)
        XCTAssertEqual(stopped.status, .running)
    }

    // MARK: - The two updates against the one

    static func goal(_ name: String, _ fact: Int, _ priority: Int) -> GOAPGoal<BooleanWorldState> {
        GOAPGoal(name: name, conditions: facts([fact: true]), priority: priority)
    }

    static func action(_ name: String, _ needs: [Int: Bool], _ gives: [Int: Bool], cost: Int = 1) -> Flat {
        Flat(name: name, cost: cost, preconditions: facts(needs), effects: facts(gives))
    }

    /// Runs an agent that searches in its update beside one whose update is
    /// split in two — the first not searching, the second finishing it — and
    /// asks that they stand alike after every exchange. `told[i]` is said to
    /// both before update `i`.
    func assertTheSame(
        _ make: () -> Agent, told: [(inout Agent) -> Void] = [], worlds: [BooleanWorldState],
        elapsed: Int = 1, file: StaticString = #filePath, line: UInt = #line
    ) -> [GOAPAgentUpdate<Flat>] {
        var whole = make()
        var split = make()
        var said: [GOAPAgentUpdate<Flat>] = []
        for (number, world) in worlds.enumerated() {
            if number < told.count {
                told[number](&whole)
                told[number](&split)
            }
            let expected = whole.update(observing: world, elapsed: elapsed)
            var last = split.update(observing: world, elapsed: elapsed, searching: false)
            if split.hasUnansweredSearches { last = split.update(observing: world, elapsed: 0) }
            let at = "update \(number)"
            XCTAssertEqual(last.goal?.name, expected.goal?.name, at, file: file, line: line)
            XCTAssertEqual(last.current?.name, expected.current?.name, at, file: file, line: line)
            XCTAssertEqual(last.status, expected.status, at, file: file, line: line)
            XCTAssertEqual(last.isHeldByInertia, expected.isHeldByInertia, at, file: file, line: line)
            XCTAssertEqual(split.diagnostics.searchCount, whole.diagnostics.searchCount, at, file: file, line: line)
            XCTAssertEqual(split.hasUnansweredSearches, whole.hasUnansweredSearches, at, file: file, line: line)
            said.append(expected)
        }
        return said
    }

    func testTheRestOfAnUpdateIsNotHeldByInertiaForWhatItsFirstPartBegan() {
        // A step is done in the very update in which a goal that matters
        // more turns up. The first part of the update moves on to the next
        // step, which then holds for three updates — and must not hold the
        // second part, whose business is that other goal.
        let actions = [
            Self.action("a", [:], [0: true]), Self.action("b", [0: true], [1: true]),
            Self.action("flee", [5: true], [6: true]),
        ]
        let goals = [Self.goal("low", 1, 1), Self.goal("safe", 6, 9)]
        let calm = Self.facts([0: false, 1: false, 5: false, 6: true])
        let alarm = Self.facts([0: true, 1: false, 5: true, 6: false])
        let said = assertTheSame(
            { Agent(goals: goals, actions: actions, inertia: { _ in 3 }) },
            worlds: [calm, calm, calm, alarm, alarm, alarm, alarm, alarm]
        )
        XCTAssertEqual(said[3].current?.name, "flee", "the scenario is the one meant")
        XCTAssertEqual(said[3].goal?.name, "safe")
    }

    func testAnActionBegunAgainInTheSameMomentHasBeenRunningSinceItFirstBegan() {
        // The door of the test above, held for four updates from the time
        // it was first opened: let go and taken up again in one moment, it
        // is held no longer than if it had never been let go.
        let actions = [
            Self.action("open", [:], [0: true]), Self.action("enter", [0: true, 2: false], [1: true]),
            Self.action("rest", [0: true], [2: false]),
        ]
        let inside = Self.goal("inside", 1, 1)
        let fresh = Self.facts([0: false, 1: false, 2: false])
        let tired = Self.facts([0: false, 1: false, 2: true])
        let opened = Self.facts([0: true, 1: false, 2: true])
        let said = assertTheSame(
            { Agent(goals: [inside], actions: actions, inertia: { _ in 4 }) },
            worlds: [fresh, fresh, fresh, fresh, tired, opened, opened, opened]
        )
        XCTAssertTrue(said[1].isHeldByInertia)
        XCTAssertEqual(said[4].current?.name, "open", "carried on by the plan that replaced the first")
        XCTAssertFalse(said[5].isHeldByInertia, "the four updates are counted from when the door was first opened")
        XCTAssertEqual(said[5].current?.name, "rest")
    }

    func testAnActionTheWholeUpdateComesBackToKeepsItsClockWhateverWasAnnouncedOnTheWay() {
        // "prepare, work, finish" is under way and at "work" when two
        // things happen at once: what "prepare" did is undone, which sends
        // the plan back to "prepare" — and a goal that matters more stops
        // holding, whose plan is "work" alone. An update that searches sees
        // both and lets "work" carry on. Split in two, the first part
        // announces "prepare" and the second "work" again; the time "work"
        // holds for is still counted from when it first began.
        let actions = [
            Self.action("prepare", [4: false], [0: true]),
            Self.action("work", [:], [4: true, 5: true]),
            Self.action("finish", [0: true, 4: true], [2: true]),
        ]
        let goals = [Self.goal("done", 2, 1), Self.goal("kept", 5, 9)]
        let start = Self.facts([0: false, 2: false, 4: false, 5: true])
        let prepared = Self.facts([0: true, 2: false, 4: false, 5: true])
        let undone = Self.facts([0: false, 2: false, 4: false, 5: false])
        let worked = Self.facts([0: false, 2: false, 4: true, 5: true])
        let said = assertTheSame(
            { Agent(goals: goals, actions: actions, inertia: { $0.name == "work" ? 3 : 0 }) },
            worlds: [start, prepared, prepared, prepared, undone, worked, worked]
        )
        XCTAssertEqual(said[1].started?.name, "work")
        XCTAssertTrue(said[3].isHeldByInertia)
        XCTAssertEqual(said[4].goal?.name, "kept", "the scenario is the one meant")
        XCTAssertEqual(said[4].current?.name, "work")
        XCTAssertNil(said[4].ended, "an update that searches lets it carry on")
        XCTAssertFalse(said[5].isHeldByInertia)
    }

    func testAnActionWhoseStepWasDoneAndIsBegunAgainForAnotherGoalStartsItsClockAfresh() {
        // "dig" has done its part of "dig, plant" when a goal that matters
        // more stops holding, whose plan is "dig" again. That is a step
        // done and a new one begun, for the update that searches as for the
        // two that share the work: the time it holds for starts over.
        let actions = [
            Self.action("dig", [:], [0: true, 7: true]),
            Self.action("plant", [0: true], [1: true]),
        ]
        let goals = [Self.goal("garden", 1, 1), Self.goal("ditch", 7, 9)]
        let start = Self.facts([0: false, 1: false, 7: true])
        let dug = Self.facts([0: true, 1: false, 7: false])
        let said = assertTheSame(
            { Agent(goals: goals, actions: actions, inertia: { $0.name == "dig" ? 3 : 0 }) },
            worlds: [start, start, start, dug, dug, dug, dug, dug]
        )
        XCTAssertEqual(said[3].ended?.reason, .completed, "the scenario is the one meant")
        XCTAssertEqual(said[3].started?.name, "dig")
        XCTAssertEqual(said[3].goal?.name, "ditch")
        XCTAssertTrue(said[4].isHeldByInertia, "held anew from when it was begun again")
    }

    func testAChangeOfGoalsIsNotUsedUpByTheUpdateThatDoesNotSearch() {
        // "mid" has a plan from the first update that the second world no
        // longer fits. With a long wait between searches it would be left
        // to wait — but the goals have just changed, which is worth a
        // search at once. The update that does not search stops at "top",
        // which goes unasked; the change of goals has to be there still for
        // the update that finishes it.
        let actions = [
            Self.action("lowA", [:], [0: true]), Self.action("m1", [3: true], [1: true]),
            Self.action("m0", [:], [3: true]), Self.action("t", [8: true], [9: true]),
            Self.action("t0", [7: true], [8: true]), Self.action("un7", [6: true, 5: true], [7: true]),
            Self.action("s5", [:], [5: true, 6: false]), Self.action("s6", [:], [6: true, 5: false]),
        ]
        let low = Self.goal("low", 0, 5)
        let top = Self.goal("top", 9, 20)
        let base: [Int: Bool] = [0: false, 1: false, 3: true, 5: false, 6: false, 7: false, 8: false, 9: false]
        var moved = base
        moved[3] = false
        let said = assertTheSame(
            {
                Agent(
                    goals: [low, Self.goal("mid", 1, 0)], actions: actions, strategy: .maxUtility,
                    policy: GOAPAgentPolicy(retryInterval: 10)
                )
            },
            told: [{ _ in }, { $0.setGoals([low, Self.goal("mid", 1, 15), top]) }, { _ in }],
            worlds: [Self.facts(base), Self.facts(moved), Self.facts(moved), Self.facts(moved)]
        )
        XCTAssertEqual(said[1].goal?.name, "mid", "the scenario is the one meant")
    }

    func testAGoalSetAsideByAStoppedSearchIsNotPassedOverByTheUpdateThatFinishesAnother() {
        /// Tells the planner to stop from its second look on, while `on`.
        final class Stopper: @unchecked Sendable {
            var on = false
            var looks = 0
            func stop() -> Bool {
                guard on else { return false }
                looks += 1
                return looks > 1
            }
        }
        // A search for "a" long enough to be stopped part of the way: its
        // one action is dear, and there are seven facts to switch about.
        var start: [Int: Bool] = [0: false, 1: false, 2: false, 5: false, 6: false]
        var switches: [Flat] = []
        for fact in 20..<27 {
            start[fact] = false
            switches.append(Self.action("on\(fact)", [fact: false], [fact: true]))
            switches.append(Self.action("off\(fact)", [fact: true], [fact: false]))
        }
        let actions = [Self.action("x", [:], [0: true], cost: 50)] + switches + [
            Self.action("y", [:], [1: true]), Self.action("s5", [:], [5: true, 6: false]),
            Self.action("s6", [:], [6: true, 5: false]), Self.action("z", [6: true, 5: true], [2: true]),
        ]
        let a = Self.goal("a", 0, 5)
        let b = Self.goal("b", 1, 1)
        // Unreachable, but only a search can tell.
        let new = Self.goal("new", 2, 9)
        let world = Self.facts(start)

        for strategy in [GoalSelectionStrategy.priority, .maxUtility] {
            let stopper = Stopper()
            var planner = GOAPPlanner<BooleanWorldState>()
            planner.shouldStop = { stopper.stop() }
            var seed = Agent(goals: [a, b], actions: actions, strategy: strategy, planner: planner)
            // The search for "a" has its turn and is stopped: set aside.
            stopper.on = true
            seed.update(observing: world)
            stopper.on = false
            XCTAssertTrue(seed.setAside.contains("a"), "\(strategy): the scenario is the one meant")
            // Nothing is owed: an update that searches goes straight to "a".
            seed.setGoals(strategy == .priority ? [a, new] : [a, new, b])
            seed.owed = []

            let said = assertTheSame({ seed }, worlds: [world, world, world])
            // By priority "a" is taken up at once; by utility its dear
            // action loses to "b", once it has been searched for.
            XCTAssertEqual(said[0].goal?.name, strategy == .priority ? "a" : "b", "\(strategy)")
        }
    }

    // MARK: - With a scheduler

    func testAnAgentSentToAWorkerComesBackWithItsSearchesDone() async {
        let scheduler = GOAPPlanScheduler<String, GOAPAgentTurn<Flat>>(maxConcurrentSearches: 1)
        var agent = Agent(goals: [Self.warm], actions: Self.actions)
        agent.update(observing: Self.cold, elapsed: 4, searching: false)
        XCTAssertTrue(agent.hasUnansweredSearches)

        scheduler.submitUpdate(for: "guard", revision: 7, of: agent, observing: Self.cold)
        await scheduler.waitUntilIdle()
        let answers = await scheduler.drainCompleted()
        XCTAssertEqual(answers.count, 1)
        guard let turn = answers.first?.output else { return }
        XCTAssertEqual(answers.first?.revision, 7)
        XCTAssertEqual(turn.update.status, .running)
        XCTAssertEqual(turn.update.started?.name, "getAxe")
        XCTAssertEqual(turn.agent.currentAction?.name, "getAxe")
        XCTAssertEqual(turn.agent.time, 4)
        XCTAssertFalse(turn.agent.hasUnansweredSearches)
        XCTAssertFalse(turn.agent.planner.stopsWhenTaskIsCancelled, "the planner comes back as it went")

        // At home again, it carries on without a search.
        agent = turn.agent
        let next = agent.update(observing: Self.cold.applying(Self.actions[0].effects), searching: false)
        XCTAssertEqual(next.current?.name, "chop")
        XCTAssertFalse(agent.hasUnansweredSearches)
    }

    func testAnAgentsUpdateThatIsGivenUpStopsSearching() async {
        let scheduler = GOAPPlanScheduler<String, GOAPAgentTurn<Flat>>(maxConcurrentSearches: 1)
        let problem = PlanSchedulerTests.hopeless()
        var planner = GOAPPlanner<BooleanWorldState>(maxNodes: 50_000_000)
        let looks = Shared(0)
        let began = Shared(false)
        planner.shouldStop = {
            looks.change { $0 += 1 }
            began.change { $0 = true }
            return false
        }
        let goal = GOAPGoal<BooleanWorldState>(name: "both", conditions: problem.goal)
        let agent = Agent(goals: [goal], actions: problem.actions, planner: planner)
        scheduler.submitUpdate(for: "guard", of: agent, observing: problem.start, elapsed: 1)
        await PlanSchedulerTests.until(began)
        XCTAssertTrue(began.now)
        scheduler.cancel(for: "guard")
        await scheduler.waitUntilIdle()
        XCTAssertLessThan(looks.now, PlanSchedulerTests.looksInAHopelessSearch / 2)
        let answers = await scheduler.drainCompleted()
        XCTAssertTrue(answers.isEmpty)
    }

    /// A crowd run the way a game would run it: every frame each agent at
    /// home is updated without searching and does what it is told; one that
    /// is left without an answer goes to the scheduler and is left alone
    /// until it is back. Each ends up having done exactly what an agent
    /// that searches for itself does, in the same order.
    func testACrowdRunThroughASchedulerDoesWhatACrowdThatSearchesAtHomeDoes() async {
        struct NPC {
            var agent: Agent
            var world: BooleanWorldState
            var isAway = false
            var done: [String] = []
        }
        var generator = PropertyBasedTests.SplitMix64(state: 0xC20D)
        let goals = [Self.warm, Self.calm]
        func member(_ number: Int) -> NPC {
            var world = BooleanWorldState()
            for fact in 0..<4 { world.set(fact, to: Int.random(in: 0..<4, using: &generator) == 0) }
            let strategy: GoalSelectionStrategy = number % 2 == 0 ? .priority : .maxUtility
            return NPC(agent: Agent(goals: goals, actions: Self.actions, strategy: strategy), world: world)
        }
        var crowd = (0..<120).map(member)

        // What each does when it searches for itself.
        var expected: [[String]] = []
        for npc in crowd {
            var alone = npc
            for _ in 0..<12 {
                guard let current = alone.agent.update(observing: alone.world).current else { break }
                alone.done.append(current.name)
                alone.world = alone.world.applying(current.effects)
            }
            expected.append(alone.done)
        }

        let scheduler = GOAPPlanScheduler<Int, GOAPAgentTurn<Flat>>(maxConcurrentSearches: 3)
        // What an update says to do is done on the spot: the action's
        // effects come true, and the next update finds the step complete.
        func act(on update: GOAPAgentUpdate<Flat>, for npc: inout NPC) {
            guard let current = update.current else { return }
            npc.done.append(current.name)
            npc.world = npc.world.applying(current.effects)
        }
        var frames = 0
        var sent = 0
        while frames < 5_000 {
            frames += 1
            for index in crowd.indices where !crowd[index].isAway {
                let update = crowd[index].agent.update(observing: crowd[index].world, searching: false)
                if crowd[index].agent.hasUnansweredSearches {
                    // Whatever this update said, the one that comes back
                    // says it again or says better: that is the one acted on.
                    let priority: GOAPPlanPriority = index % 3 == 0 ? .high : .background
                    scheduler.submitUpdate(
                        for: index, priority: priority, of: crowd[index].agent, observing: crowd[index].world
                    )
                    crowd[index].isAway = true
                    sent += 1
                } else {
                    act(on: update, for: &crowd[index])
                }
            }
            for answer in await scheduler.drainCompleted() {
                crowd[answer.id].agent = answer.output.agent
                crowd[answer.id].isAway = false
                act(on: answer.output.update, for: &crowd[answer.id])
            }
            if crowd.allSatisfy({ !$0.isAway && $0.agent.status != .running }) { break }
            await Task.yield()
        }

        XCTAssertLessThan(frames, 5_000, "the crowd never came to rest")
        XCTAssertGreaterThan(sent, 100)
        for (index, npc) in crowd.enumerated() {
            XCTAssertEqual(npc.done, expected[index], "member \(index)")
            XCTAssertEqual(npc.agent.status, .idle, "member \(index)")
        }
        let statistics = await scheduler.statistics()
        XCTAssertEqual(statistics.submitted, sent)
        XCTAssertEqual(statistics.delivered, sent)
        XCTAssertEqual(statistics.superseded, 0)
    }
}
