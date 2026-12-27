import XCTest
@testable import SwiftGOAP

/// Randomised checks of things that hold whatever the problem: what a plan
/// costs against the cheapest there is, where a plan can be picked up again,
/// what an agent may and may not do from one update to the next, and what a
/// hierarchy's plan is made of.
///
/// Every test draws its cases through `Fuzz`: a seed and a count of its own
/// in CI, `SWIFTGOAP_FUZZ_SEED` and `SWIFTGOAP_FUZZ_ITERATIONS` for a longer
/// or a different look, and on a failure the command that runs it again.
final class FuzzTests: XCTestCase {
    typealias Generator = Fuzz.Generator
    typealias Flat = BasicAction<BooleanWorldState>

    // MARK: - The cheapest plan there is, found another way

    /// Dijkstra's search: no heuristic, nothing taken on trust from the
    /// planner but the state's own operations.
    enum Cheapest {
        /// What the cheapest plan from `start` to `goal` costs, or `nil` if
        /// there is none. `complete` is `false` when more than `limit` states
        /// were finished without an answer.
        static func cost<Action: GOAPAction>(
            from start: Action.State, goal: Action.State.Conditions, actions: [Action], limit: Int
        ) -> (cost: Int?, complete: Bool) {
            var states = [start]
            var best: [Action.State: Int] = [start: 0]
            var finished: Set<Action.State> = []
            // A binary heap of (cost, place in `states`).
            var heap: [(cost: Int, state: Int)] = [(0, 0)]

            func push(_ entry: (cost: Int, state: Int)) {
                heap.append(entry)
                var child = heap.count - 1
                while child > 0 {
                    let parent = (child - 1) / 2
                    guard heap[child].cost < heap[parent].cost else { break }
                    heap.swapAt(child, parent)
                    child = parent
                }
            }
            func pop() -> (cost: Int, state: Int) {
                let top = heap[0]
                heap[0] = heap[heap.count - 1]
                heap.removeLast()
                var parent = 0
                while true {
                    var least = parent
                    for child in [2 * parent + 1, 2 * parent + 2] where child < heap.count && heap[child].cost < heap[least].cost {
                        least = child
                    }
                    if least == parent { break }
                    heap.swapAt(parent, least)
                    parent = least
                }
                return top
            }

            while !heap.isEmpty {
                let (cost, place) = pop()
                let state = states[place]
                guard finished.insert(state).inserted else { continue }
                if state.satisfies(goal) { return (cost, true) }
                if finished.count > limit { return (nil, false) }
                for action in actions where state.satisfies(action.preconditions) {
                    let next = state.applying(action.effects)
                    let through = cost + action.cost(in: state)
                    if through < best[next] ?? .max {
                        best[next] = through
                        states.append(next)
                        push((through, states.count - 1))
                    }
                }
            }
            return (nil, true)
        }
    }

    /// A plan is what it says: each action can be done where it comes, the
    /// states are the ones the actions make, the last of them meets the
    /// goal, and the cost is the sum of what the actions cost there.
    private func assertHolds<Action: GOAPAction>(
        _ plan: GOAPPlan<Action>, from start: Action.State, reaching goal: Action.State.Conditions, _ at: String
    ) where Action.State: Equatable {
        XCTAssertEqual(plan.states.count, plan.actions.count + 1, at)
        var state = start
        var cost = 0
        for (place, action) in plan.actions.enumerated() {
            XCTAssertEqual(plan.states[place], state, "\(at), before step \(place)")
            XCTAssertTrue(state.satisfies(action.preconditions), "\(at): step \(place) cannot be taken")
            cost += action.cost(in: state)
            state = state.applying(action.effects)
        }
        XCTAssertEqual(plan.states.last, state, at)
        XCTAssertTrue(state.satisfies(goal), "\(at): the plan does not reach the goal")
        XCTAssertEqual(plan.totalCost, cost, at)
    }

    /// Where no action can put right more facts than it costs, the count of
    /// facts still wrong never overestimates, and the plan is the cheapest.
    func testAPlanIsTheCheapestWhereTheHeuristicCannotOverestimate() {
        let fuzz = Fuzz(self, seed: 0xC4EA_9E57, cases: 400)
        var generator = fuzz.generator
        var plans = 0
        var longPlans = 0
        var none = 0

        for index in 0..<fuzz.cases {
            fuzz.begin(index)
            let facts = 10
            var actions: [Flat] = []
            for number in 0..<Int.random(in: 8...20, using: &generator) {
                var gives = SearchTableTests.partial(facts: facts, upTo: 2, &generator)
                if gives.mask == 0 { gives.set(number % facts, to: Bool.random(using: &generator)) }
                // An action costs at least a point for each fact it names.
                let cost = gives.mask.nonzeroBitCount + Int.random(in: 0...3, using: &generator)
                actions.append(Flat(
                    name: "a\(number)", cost: max(1, cost),
                    preconditions: SearchTableTests.partial(facts: facts, upTo: 2, &generator), effects: gives
                ))
            }
            var start = BooleanWorldState()
            for fact in 0..<facts { start.set(fact, to: Bool.random(using: &generator)) }
            let goal = SearchTableTests.partial(facts: facts, upTo: 3, &generator)

            let cheapest = Cheapest.cost(from: start, goal: goal, actions: actions, limit: 5_000)
            XCTAssertTrue(cheapest.complete, "case \(index)")
            let report = GOAPPlanner<BooleanWorldState>(maxNodes: 20_000).search(from: start, goal: goal, actions: actions)
            XCTAssertNotEqual(report.failure, .nodeLimitReached, "case \(index)")
            XCTAssertEqual(report.plan?.totalCost, cheapest.cost, "case \(index)")
            XCTAssertEqual(
                GOAPPlanner<BooleanWorldState>(maxNodes: 20_000).plan(from: start, goal: goal, actions: actions)?.totalCost,
                cheapest.cost, "case \(index), plan"
            )
            if let plan = report.plan { assertHolds(plan, from: start, reaching: goal, "case \(index)") }
            if let plan = report.plan, !plan.isEmpty {
                plans += 1
                if plan.count >= 3 { longPlans += 1 }
            } else if report.plan == nil {
                none += 1
            }
        }
        fuzz.finish()
        if fuzz.isStandard {
            XCTAssertGreaterThan(plans, 50)
            XCTAssertGreaterThan(longPlans, 2)
            XCTAssertGreaterThan(none, 60)
        }
    }

    /// In general the heuristic can overestimate, and a plan may then cost
    /// more than the cheapest. It is never cheaper, and there is a plan
    /// exactly when there is one to find.
    ///
    /// Taking up again a state reached more cheaply sees to most of what an
    /// overestimate could do — on this test's own seed and count every plan
    /// does cost the least there is — but not to all of it: over forty
    /// thousand cases about one plan in a thousand costs more. So the least
    /// is not promised, and not asked for here.
    func testAPlanIsNeverCheaperThanTheCheapestAndThereIsOneWheneverThereCanBe() {
        let fuzz = Fuzz(self, seed: 0x0B71_3A1, cases: 500)
        var generator = fuzz.generator
        var compared = 0
        var none = 0

        for index in 0..<fuzz.cases {
            fuzz.begin(index)
            let problem = SearchTableTests.booleanProblem(index, &generator)
            let actions = problem.actions
            let cheapest = Cheapest.cost(from: problem.start, goal: problem.goal, actions: actions, limit: 20_000)
            guard cheapest.complete else { continue }
            // Twelve facts at most, all known, so 4 096 states. A state can
            // be taken up more than once, which makes this no proof; but a
            // search that expands twelve times that has gone wrong.
            let report = GOAPPlanner<BooleanWorldState>(maxNodes: 50_000)
                .search(from: problem.start, goal: problem.goal, actions: actions)
            XCTAssertNotEqual(report.failure, .nodeLimitReached, "case \(index)")
            XCTAssertEqual(report.plan == nil, cheapest.cost == nil, "case \(index): a plan exactly when there is one")
            // `plan` asks first whether the goal is within reach of the
            // actions at all, and may not turn away one that is.
            let planned = GOAPPlanner<BooleanWorldState>(maxNodes: 50_000)
                .plan(from: problem.start, goal: problem.goal, actions: actions)
            XCTAssertEqual(planned?.totalCost, report.plan?.totalCost, "case \(index): plan and search")
            if let plan = report.plan, let least = cheapest.cost {
                XCTAssertGreaterThanOrEqual(plan.totalCost, least, "case \(index)")
                assertHolds(plan, from: problem.start, reaching: problem.goal, "case \(index)")
                compared += 1
            } else {
                none += 1
            }
        }
        fuzz.finish()
        if fuzz.isStandard {
            XCTAssertGreaterThan(compared, 150)
            XCTAssertGreaterThan(none, 150)
        }
    }

    func testAPlanOverMixedFactsIsNeverCheaperThanTheCheapest() {
        let fuzz = Fuzz(self, seed: 0x41C4_C4EA, cases: 250)
        var generator = fuzz.generator
        var compared = 0
        var none = 0

        for index in 0..<fuzz.cases {
            fuzz.begin(index)
            let problem = MixedProblem.random(&generator).library
            // Numbers can grow without end; a problem either search does not
            // get to the bottom of says nothing.
            let cheapest = Cheapest.cost(from: problem.start, goal: problem.goal, actions: problem.actions, limit: 1_500)
            guard cheapest.complete else { continue }
            let report = GOAPPlanner<RichWorldState<MixedFact>>(maxNodes: 20_000)
                .search(from: problem.start, goal: problem.goal, actions: problem.actions)
            guard report.failure != .nodeLimitReached else { continue }
            XCTAssertEqual(report.plan == nil, cheapest.cost == nil, "case \(index): a plan exactly when there is one")
            let planned = GOAPPlanner<RichWorldState<MixedFact>>(maxNodes: 20_000)
                .plan(from: problem.start, goal: problem.goal, actions: problem.actions)
            XCTAssertEqual(planned?.totalCost, report.plan?.totalCost, "case \(index): plan and search")
            if let plan = report.plan, let least = cheapest.cost {
                XCTAssertGreaterThanOrEqual(plan.totalCost, least, "case \(index)")
                assertHolds(plan, from: problem.start, reaching: problem.goal, "case \(index)")
                compared += 1
            } else {
                none += 1
            }
        }
        fuzz.finish()
        if fuzz.isStandard {
            XCTAssertGreaterThan(compared, 50)
            XCTAssertGreaterThan(none, 30)
        }
    }

    // MARK: - Picking a plan up again

    /// `resumeIndex` is the last place from which the rest of a plan still
    /// reaches the goal. Tried here from every state along the plan and from
    /// states knocked a little off it, against trying every place in turn.
    func testAPlanIsPickedUpAtTheLastPlaceThatStillLeadsToTheGoal() {
        let fuzz = Fuzz(self, seed: 0x4E5_07E, cases: 400)
        var generator = fuzz.generator
        var asked = 0
        var nowhere = 0
        var ahead = 0

        for index in 0..<fuzz.cases {
            fuzz.begin(index)
            let problem = SearchTableTests.booleanProblem(index, &generator)
            let actions = problem.actions
            guard let plan = GOAPPlanner<BooleanWorldState>(maxNodes: problem.maxNodes)
                .plan(from: problem.start, goal: problem.goal, actions: actions), !plan.isEmpty else { continue }

            func lastPlaceThatWorks(from state: BooleanWorldState) -> Int? {
                for place in stride(from: plan.count, through: 0, by: -1) {
                    if let rest = plan.replayed(from: state, startingAt: place),
                       rest.states[rest.states.count - 1].satisfies(problem.goal) { return place }
                }
                return nil
            }

            for (step, state) in plan.states.enumerated() {
                // On the plan: its own place works, so the answer is there or later.
                let onPlan = plan.resumeIndex(from: state, goal: problem.goal)
                XCTAssertEqual(onPlan, lastPlaceThatWorks(from: state), "case \(index), step \(step)")
                XCTAssertGreaterThanOrEqual(onPlan ?? -1, step, "case \(index), step \(step)")
                if (onPlan ?? step) > step { ahead += 1 }

                // Off it by one fact.
                var moved = state
                let known = (0..<64).filter { state.get($0) != nil }
                guard let fact = known.randomElement(using: &generator), let value = state.get(fact) else { continue }
                moved.set(fact, to: !value)
                let found = plan.resumeIndex(from: moved, goal: problem.goal)
                XCTAssertEqual(found, lastPlaceThatWorks(from: moved), "case \(index), step \(step), fact \(fact) changed")
                asked += 1
                if found == nil { nowhere += 1 }
            }
        }
        fuzz.finish()
        if fuzz.isStandard {
            XCTAssertGreaterThan(asked, 200)
            XCTAssertGreaterThan(nowhere, 50)
            XCTAssertGreaterThan(ahead, 0)
        }
    }

    // MARK: - An agent, update after update

    typealias Agent = GOAPAgent<Flat>

    /// A small world for an agent: some facts, some actions over them, a few
    /// goals of different worth.
    struct Errand {
        var start: BooleanWorldState
        var actions: [Flat]
        var goals: [GOAPGoal<BooleanWorldState>]
        let facts = 8

        init(_ generator: inout Generator) {
            start = BooleanWorldState()
            for fact in 0..<8 { start.set(fact, to: Bool.random(using: &generator)) }
            actions = (0..<Int.random(in: 5...12, using: &generator)).map { number in
                var effects = SearchTableTests.partial(facts: 8, upTo: 2, &generator)
                if effects.mask == 0 { effects.set(number % 8, to: Bool.random(using: &generator)) }
                return Flat(
                    name: "a\(number)", cost: Int.random(in: 1...4, using: &generator),
                    preconditions: SearchTableTests.partial(facts: 8, upTo: 1, &generator), effects: effects
                )
            }
            // Goals taken from where a few actions lead, so that most can be
            // reached, at least from the start: each asks for a fact or two
            // as some walk through the actions leaves them.
            let actions = self.actions
            let start = self.start
            goals = (0..<Int.random(in: 2...3, using: &generator)).map { number in
                var reached = start
                for _ in 0..<Int.random(in: 2...6, using: &generator) {
                    guard let step = actions.filter({ reached.satisfies($0.preconditions) }).randomElement(using: &generator) else { break }
                    reached = reached.applying(step.effects)
                }
                var conditions = BooleanWorldState()
                let changed = (0..<8).filter { reached.get($0) != start.get($0) }
                for fact in changed.shuffled(using: &generator).prefix(Int.random(in: 1...2, using: &generator)) {
                    conditions.set(fact, to: reached.get(fact)!)
                }
                // Nothing changed on that walk: ask for something anyway.
                if conditions.mask == 0 { conditions.set(number, to: !(start.get(number) ?? false)) }
                return GOAPGoal(name: "g\(number)", conditions: conditions, priority: 10 - number * 3 + Int.random(in: 0...1, using: &generator))
            }
        }
    }

    /// An agent is led through a world that sometimes does what the agent's
    /// action says, sometimes does nothing, sometimes does something else,
    /// and sometimes has the action fail. After every update, what the agent
    /// says it is doing has to be something it can do.
    func testWhateverHappensAnAgentOnlyEverDoesWhatItCan() {
        let fuzz = Fuzz(self, seed: 0xA6E_27, cases: 300)
        var generator = fuzz.generator
        var running = 0
        var idle = 0
        var stuck = 0
        var failures = 0
        var preempted = 0

        for index in 0..<fuzz.cases {
            fuzz.begin(index)
            let errand = Errand(&generator)
            let strategy: GoalSelectionStrategy = Bool.random(using: &generator) ? .priority : .maxUtility
            // Asked again as soon as the world moves, so that what the agent
            // knows is never older than the world it is in.
            let policy = GOAPAgentPolicy(failureCooldown: 3, maxFailureCooldown: 12, retryInterval: 0)
            let actions = errand.actions
            var agent = Agent(goals: errand.goals, actions: actions, strategy: strategy, policy: policy)
            // The same agent with its actions behind a closure, and one whose
            // planner searches for every goal: what they decide is the same.
            var generated = Agent(goals: errand.goals, actionsFor: { _ in actions }, strategy: strategy, policy: policy)
            var searching = Agent(
                goals: errand.goals, actions: actions, strategy: strategy,
                planner: GOAPPlanner(checksReachability: false), policy: policy
            )
            var world = errand.start
            var before: Flat? = nil
            for tick in 0..<30 {
                let at = "case \(index), update \(tick)"
                // A copy updated the same way decides the same.
                var copy = agent
                let update = agent.update(observing: world)
                let again = copy.update(observing: world)
                XCTAssertEqual(again.current?.name, update.current?.name, at)
                XCTAssertEqual(again.status, update.status, at)

                let other = generated.update(observing: world)
                XCTAssertEqual(other.status, update.status, "\(at): actions from a closure")
                XCTAssertEqual(other.current?.name, update.current?.name, "\(at): actions from a closure")
                XCTAssertEqual(other.goal?.name, update.goal?.name, "\(at): actions from a closure")
                let third = searching.update(observing: world)
                XCTAssertEqual(third.status, update.status, "\(at): every goal searched for")
                XCTAssertEqual(third.current?.name, update.current?.name, "\(at): every goal searched for")
                XCTAssertEqual(third.goal?.name, update.goal?.name, "\(at): every goal searched for")

                // What ended is what was being done, and what started is what is being done.
                if let ended = update.ended { XCTAssertEqual(ended.action.name, before?.name, at) }
                if let started = update.started { XCTAssertEqual(started.name, update.current?.name, at) }
                if update.ended?.reason == .preempted { preempted += 1 }

                switch update.status {
                case .running: running += 1
                case .idle: idle += 1
                case .stuck: stuck += 1
                }
                checkStanding(of: agent, after: update, in: world, errand: errand, at)
                before = update.current

                // What the world does next.
                switch Int.random(in: 0..<20, using: &generator) {
                case 0..<9:
                    if let current = update.current { world = world.applying(current.effects) }
                case 9..<11:
                    break
                case 11..<17:
                    // Something else happens: a fact or two is not what it was.
                    for _ in 0..<Int.random(in: 1...2, using: &generator) {
                        let fact = Int.random(in: 0..<errand.facts, using: &generator)
                        world.set(fact, to: !(world.get(fact) ?? false))
                    }
                default:
                    if let current = update.current {
                        failures += 1
                        agent.reportFailure(of: current)
                        generated.reportFailure(of: current)
                        searching.reportFailure(of: current)
                    }
                }
            }
        }
        fuzz.finish()
        if fuzz.isStandard {
            XCTAssertGreaterThan(running, 1_000)
            XCTAssertGreaterThan(idle, 1_000)
            XCTAssertGreaterThan(stuck, 500)
            XCTAssertGreaterThan(failures, 150)
            XCTAssertGreaterThan(preempted, 10)
        }
    }

    /// An agent whose updates do not search, each followed — where it left a
    /// search undone — by one that may, with the same state and no time
    /// passed: the way an agent is run when its searches are done on another
    /// thread. After the two it has to stand exactly where an agent stands
    /// that searched in the one update, and the first of the two must never
    /// have searched.
    ///
    /// Everything an agent can be told is in it: actions that hold for a
    /// time, failures, resets, goals and actions and strategy replaced
    /// between updates, actions from a closure, a wait between searches,
    /// and a planner that is told to stop every so often.
    func testAnAgentThatLeavesItsSearchesForLaterEndsWhereOneThatSearchesAtOnceDoes() {
        let fuzz = Fuzz(self, seed: 0x5EA2_C41A, cases: 800)
        var generator = fuzz.generator
        var decidedAlone = 0
        var leftSearches = 0
        var keptAPlanMeanwhile = 0
        var waitedWithoutAPlan = 0
        var answeredWithoutSearching = 0
        var heldByInertia = 0
        var begunAgain = 0
        var failures = 0
        var told = 0
        var stoppedByThePlanner = 0

        /// Says "stop" to every third look a planner takes, on a count of
        /// its own: two agents that make the same searches in the same
        /// order are stopped in the same places.
        final class Looks: @unchecked Sendable {
            var taken = 0
            func stop() -> Bool {
                taken += 1
                return taken % 3 == 0
            }
        }

        for index in 0..<fuzz.cases {
            fuzz.begin(index)
            let errand = Errand(&generator)
            let strategy: GoalSelectionStrategy = Bool.random(using: &generator) ? .priority : .maxUtility
            let policy = GOAPAgentPolicy(
                failureCooldown: Bool.random(using: &generator) ? 0 : 3, maxFailureCooldown: 12,
                retryInterval: Int.random(in: 0...3, using: &generator),
                utilitySwitchMargin: Int.random(in: 0...2, using: &generator)
            )
            // What kind of case: 0 is an agent left to itself, the others
            // each add one thing — a time actions hold for, actions from a
            // closure, things said to the agent between updates, a planner
            // that gets stopped.
            let kind = index % 8
            let span = kind == 1 ? Int.random(in: 1...3, using: &generator) : 0
            let actions = errand.actions
            var whole = kind == 2
                ? Agent(goals: errand.goals, actionsFor: { _ in actions }, strategy: strategy, policy: policy)
                : Agent(goals: errand.goals, actions: actions, strategy: strategy, policy: policy, inertia: { _ in span })
            var split = whole
            if kind == 7 {
                let forWhole = Looks()
                let forSplit = Looks()
                whole.planner.shouldStop = { forWhole.stop() }
                split.planner.shouldStop = { forSplit.stop() }
            }
            var world = errand.start
            // Whether the agent has only ever had the errand's own goals and
            // actions, and searches as soon as the world moves: then what
            // it is doing can be checked against the errand.
            let plain = kind == 0 && policy.retryInterval == 0
            for tick in 0..<30 {
                let at = "case \(index), update \(tick)"
                let elapsed = Int.random(in: 0...2, using: &generator)
                let expected = whole.update(observing: world, elapsed: elapsed)

                let searches = split.diagnostics.searchCount
                let first = split.update(observing: world, elapsed: elapsed, searching: false)
                // It may have had answers that take no search — a goal the
                // facts rule out — but expanded nothing for them.
                if split.diagnostics.searchCount != searches {
                    answeredWithoutSearching += 1
                    XCTAssertEqual(split.diagnostics.lastSearch?.statistics.expandedNodes, 0, "\(at): an update that was not to search did")
                    XCTAssertEqual(split.diagnostics.lastSearch?.failure, .unreachable, at)
                }
                var last = first
                if split.hasUnansweredSearches {
                    leftSearches += 1
                    // What it could not decide it left as it was: the plan
                    // it had, if that still stands, or none.
                    if first.status == .running { keptAPlanMeanwhile += 1 } else { waitedWithoutAPlan += 1 }
                    XCTAssertNotEqual(first.status, .idle, at)
                    XCTAssertFalse(first.isHeldByInertia, at)
                    XCTAssertEqual(split.diagnostics.unplannableGoals.last?.report.failure, .cancelled, at)
                    last = split.update(observing: world, elapsed: 0)
                    XCTAssertFalse(last.isHeldByInertia, "\(at): the rest of an update is not held for what its first part began")
                    // An action let go for want of a plan and begun again.
                    if let ended = first.ended, ended.action.name == last.started?.name { begunAgain += 1 }
                } else {
                    decidedAlone += 1
                }
                if expected.isHeldByInertia { heldByInertia += 1 }
                // Nothing is left over, unless the planner was stopped — and
                // then it was stopped for both.
                XCTAssertEqual(split.hasUnansweredSearches, whole.hasUnansweredSearches, at)
                if kind != 7 { XCTAssertFalse(split.hasUnansweredSearches, at) }
                if whole.hasUnansweredSearches { stoppedByThePlanner += 1 }

                XCTAssertEqual(last.status, expected.status, at)
                XCTAssertEqual(last.current?.name, expected.current?.name, at)
                XCTAssertEqual(last.goal?.name, expected.goal?.name, at)
                XCTAssertEqual(last.isHeldByInertia, expected.isHeldByInertia, at)
                XCTAssertEqual(last.search ?? first.search, expected.search, "\(at): why it searched")
                XCTAssertEqual(split.time, whole.time, at)
                XCTAssertEqual(split.plan?.actions.map(\.name), whole.plan?.actions.map(\.name), at)
                XCTAssertEqual(split.stepIndex, whole.stepIndex, at)
                XCTAssertEqual(split.diagnostics.searchCount, whole.diagnostics.searchCount, "\(at): searches")
                XCTAssertEqual(split.diagnostics.bannedActions, whole.diagnostics.bannedActions, at)
                XCTAssertEqual(
                    split.diagnostics.unplannableGoals.map(\.goal), whole.diagnostics.unplannableGoals.map(\.goal), at
                )
                if plain { checkStanding(of: split, after: last, in: world, errand: errand, at) }

                switch Int.random(in: 0..<20, using: &generator) {
                case 0..<8:
                    if let current = expected.current { world = world.applying(current.effects) }
                case 8..<10:
                    break
                case 10..<15:
                    for _ in 0..<Int.random(in: 1...2, using: &generator) {
                        let fact = Int.random(in: 0..<errand.facts, using: &generator)
                        world.set(fact, to: !(world.get(fact) ?? false))
                    }
                case 15..<17:
                    if let current = expected.current {
                        failures += 1
                        whole.reportFailure(of: current)
                        split.reportFailure(of: current)
                    }
                default:
                    // Something said to the agent, the same to both.
                    guard kind >= 3 else { break }
                    told += 1
                    switch kind {
                    case 3:
                        if Bool.random(using: &generator) {
                            whole.reset()
                            split.reset()
                        } else {
                            whole.reconsider()
                            split.reconsider()
                        }
                    case 4:
                        var fewer = actions
                        fewer.remove(at: Int.random(in: 0..<fewer.count, using: &generator))
                        whole.setActions(fewer)
                        split.setActions(fewer)
                    case 5:
                        var goals = errand.goals.filter { _ in Int.random(in: 0..<4, using: &generator) > 0 }
                        if goals.isEmpty { goals = errand.goals }
                        goals = goals.map {
                            GOAPGoal(name: $0.name, conditions: $0.conditions, priority: Int.random(in: 0...20, using: &generator))
                        }
                        whole.setGoals(goals)
                        split.setGoals(goals)
                    default:
                        let other: GoalSelectionStrategy = Bool.random(using: &generator) ? .priority : .maxUtility
                        whole.setStrategy(other)
                        split.setStrategy(other)
                    }
                }
            }
        }
        fuzz.finish()
        if fuzz.isStandard {
            XCTAssertGreaterThan(decidedAlone, 16_000)
            XCTAssertGreaterThan(leftSearches, 3_300)
            XCTAssertGreaterThan(keptAPlanMeanwhile, 300)
            XCTAssertGreaterThan(waitedWithoutAPlan, 3_000)
            XCTAssertGreaterThan(answeredWithoutSearching, 1_100)
            XCTAssertGreaterThan(heldByInertia, 400)
            XCTAssertGreaterThan(begunAgain, 320)
            XCTAssertGreaterThan(failures, 500)
            XCTAssertGreaterThan(told, 1_800)
            XCTAssertGreaterThan(stoppedByThePlanner, 110)
        }
    }

    /// What has to be true of an agent after an update that looked at the
    /// world: running, it is doing something it can do, that is not banned,
    /// on a plan that still leads to a goal not yet met; idle, every goal is
    /// met; stuck, no goal that is unmet has a plan.
    private func checkStanding(
        of agent: Agent, after update: GOAPAgentUpdate<Flat>, in world: BooleanWorldState,
        errand: Errand, _ at: String
    ) {
        let planner = GOAPPlanner<BooleanWorldState>()
        let banned = Set(agent.diagnostics.bannedActions.map(\.name))
        let unsatisfied = errand.goals.filter { !world.satisfies($0.conditions) }
        let usable = errand.actions.filter { !banned.contains($0.name) }
        switch update.status {
        case .running:
                guard let current = update.current, let goal = update.goal else {
                XCTFail("\(at): running with nothing to do")
                break
            }
            XCTAssertTrue(world.satisfies(current.preconditions), "\(at): \(current.name) cannot be done here")
            XCTAssertFalse(banned.contains(current.name), "\(at): \(current.name) is banned")
            XCTAssertTrue(errand.goals.contains { $0.name == goal.name }, at)
            XCTAssertFalse(world.satisfies(goal.conditions), "\(at): pursuing a goal that holds")
            // The rest of its plan, done as written, reaches the goal.
            if let plan = agent.plan, let step = agent.stepIndex {
                XCTAssertEqual(plan.actions[step].name, current.name, at)
                let rest = plan.replayed(from: world, startingAt: step)
                XCTAssertEqual(rest?.states.last?.satisfies(goal.conditions), true, "\(at): the plan no longer leads to the goal")
                XCTAssertFalse(plan.actions[step...].contains { banned.contains($0.name) }, "\(at): a banned action is in the plan")
            } else {
                XCTFail("\(at): running without a plan")
            }
        case .idle:
                XCTAssertNil(update.current, at)
            XCTAssertTrue(unsatisfied.isEmpty, "\(at): idle with a goal unmet")
        case .stuck:
                XCTAssertNil(update.current, at)
            XCTAssertFalse(unsatisfied.isEmpty, "\(at): stuck with every goal met")
            // And rightly: there is no plan for any goal that is unmet.
            for goal in unsatisfied {
                XCTAssertNil(
                    planner.plan(from: world, goal: goal.conditions, actions: usable),
                    "\(at): stuck, yet \(goal.name) has a plan"
                )
            }
        }
    }

    /// An agent whose actions each hold for a time of their own. For that
    /// long after an action begins, an update leaves everything as it was,
    /// whatever the world has come to; once the time is up, or the action
    /// has failed, the agent is back to doing only what it can.
    func testAnActionIsLeftAloneForAsLongAsItHoldsAndNoLonger() {
        let fuzz = Fuzz(self, seed: 0x1AE2_71A, cases: 200)
        var generator = fuzz.generator
        var held = 0
        var heldAgainstTheWorld = 0
        var letGo = 0
        var failedWhileHolding = 0

        for index in 0..<fuzz.cases {
            fuzz.begin(index)
            let errand = Errand(&generator)
            let spans = Dictionary(
                uniqueKeysWithValues: errand.actions.map { ($0.name, Int.random(in: 0...4, using: &generator)) }
            )
            var agent = Agent(
                goals: errand.goals, actions: errand.actions,
                policy: GOAPAgentPolicy(failureCooldown: 3, maxFailureCooldown: 12, retryInterval: 0),
                inertia: { spans[$0.name] ?? 0 }
            )

            var world = errand.start
            var time = 0
            var since = 0
            var before: Flat? = nil
            var goalBefore: String? = nil
            var failed = false
            for tick in 0..<40 {
                let at = "case \(index), update \(tick)"
                let elapsed = Int.random(in: 0...2, using: &generator)
                time += elapsed
                let update = agent.update(observing: world, elapsed: elapsed)
                XCTAssertEqual(agent.time, time, at)

                // An action holds from the update it began with, for its
                // span, unless it has been reported as failed.
                let inSpan = before.map { time - since < spans[$0.name]! } ?? false
                XCTAssertEqual(update.isHeldByInertia, inSpan && !failed, at)
                if update.isHeldByInertia {
                    held += 1
                    XCTAssertEqual(update.current?.name, before?.name, at)
                    XCTAssertEqual(update.goal?.name, goalBefore, at)
                    XCTAssertEqual(update.status, .running, at)
                    XCTAssertNil(update.ended, at)
                    XCTAssertNil(update.started, at)
                    XCTAssertNil(update.search, at)
                    XCTAssertFalse(update.goalChanged, at)
                    if let before, !world.satisfies(before.preconditions) { heldAgainstTheWorld += 1 }
                } else {
                    if let before {
                        if failed {
                            // Holding or not, a failed action is over.
                            XCTAssertEqual(update.ended?.action.name, before.name, at)
                            XCTAssertEqual(update.ended?.reason, .failed, at)
                            XCTAssertNotEqual(update.current?.name, before.name, at)
                            if inSpan { failedWhileHolding += 1 }
                        } else if spans[before.name]! > 0 {
                            letGo += 1
                        }
                    }
                    if let ended = update.ended { XCTAssertEqual(ended.action.name, before?.name, at) }
                    if let started = update.started { XCTAssertEqual(started.name, update.current?.name, at) }
                    XCTAssertEqual(update.goalChanged, update.goal?.name != goalBefore, at)
                    checkStanding(of: agent, after: update, in: world, errand: errand, at)
                }
                if update.started != nil { since = time }
                before = update.current
                goalBefore = update.goal?.name
                failed = false

                switch Int.random(in: 0..<20, using: &generator) {
                case 0..<9:
                    if let current = update.current { world = world.applying(current.effects) }
                case 9..<11:
                    break
                case 11..<17:
                    for _ in 0..<Int.random(in: 1...2, using: &generator) {
                        let fact = Int.random(in: 0..<errand.facts, using: &generator)
                        world.set(fact, to: !(world.get(fact) ?? false))
                    }
                default:
                    if let current = update.current {
                        agent.reportFailure(of: current)
                        failed = true
                    }
                }
            }
        }
        fuzz.finish()
        if fuzz.isStandard {
            XCTAssertGreaterThan(held, 800)
            // Held although the world no longer lets the action be done, let
            // go of when its time was up, and ended early for having failed.
            XCTAssertGreaterThan(heldAgainstTheWorld, 40)
            XCTAssertGreaterThan(letGo, 400)
            XCTAssertGreaterThan(failedWhileHolding, 150)
        }
    }

    // MARK: - Hierarchies

    typealias Task = GOAPTask<Flat>
    typealias Levels = GOAPHierarchicalPlan<Flat>

    /// Everything a hierarchy's plan promises, checked from its start:
    /// each step can be taken where it comes, a sub-plan starts where its
    /// sub-planner applies and ends in what the sub-planner set out for, and
    /// the states recorded are the states reached.
    private func check(_ plan: Levels, from start: BooleanWorldState, reaching goal: BooleanWorldState, _ at: String) {
        XCTAssertEqual(plan.states.count, plan.steps.count + 1, at)
        XCTAssertEqual(plan.states.first, start, at)
        var state = start
        for (place, step) in plan.steps.enumerated() {
            switch step {
            case .primitive(let action):
                XCTAssertTrue(state.satisfies(action.preconditions), "\(at): \(action.name) cannot be taken at step \(place)")
                state = state.applying(action.effects)
            case .subPlan(let subPlanner, let inner):
                XCTAssertTrue(state.satisfies(subPlanner.preconditions), "\(at): \(subPlanner.name) cannot be begun at step \(place)")
                check(inner, from: state, reaching: subPlanner.subGoal(from: state), "\(at), inside \(subPlanner.name)")
                state = inner.states[inner.states.count - 1]
            }
            XCTAssertEqual(plan.states[place + 1], state, "\(at): the state after step \(place)")
        }
        XCTAssertTrue(state.satisfies(goal), "\(at): the goal is not reached")
    }

    private func outcome(_ result: Result<Levels, GOAPHierarchyError>) -> String {
        switch result {
        case .success(let plan): return plan.flattened.actions.map(\.name).joined(separator: " ")
        case .failure(let error): return "\(error)"
        }
    }

    func testWhatAHierarchyPlansCanBeCarriedOutStepByStep() {
        let fuzz = Fuzz(self, seed: 0x41E2_A2C4, cases: 1_500)
        var generator = fuzz.generator
        var plans = 0
        var nested = 0
        var failed = 0
        var recovered = 0
        var inconsistent = 0
        var severalSteps = 0
        var sprung = 0

        for index in 0..<fuzz.cases {
            fuzz.begin(index)
            let facts = 10
            let primitives = (0..<Int.random(in: 6...10, using: &generator)).map { number -> Flat in
                var effects = SearchTableTests.partial(facts: facts, upTo: 2, &generator)
                if effects.mask == 0 { effects.set(number % facts, to: Bool.random(using: &generator)) }
                return Flat(
                    name: "p\(number)", cost: Int.random(in: 1...3, using: &generator),
                    preconditions: SearchTableTests.partial(facts: facts, upTo: 1, &generator), effects: effects
                )
            }
            var start = BooleanWorldState()
            for fact in 0..<facts { start.set(fact, to: Bool.random(using: &generator)) }
            // One case in six has a trap laid in it, over the last three
            // facts; see below.
            let trapped = Int.random(in: 0..<6, using: &generator) == 0
            if trapped {
                start.set(7, to: false)
                start.set(8, to: true)
                start.set(9, to: false)
            }

            // A walk through the primitives, from the start. A stretch of it
            // becomes a sub-planner: its children are the primitives walked
            // and a few more, and it promises a fact or two of what the
            // stretch changed — not all of it, so that a sub-plan leaves the
            // world a little other than the level above was told. The goal
            // is taken from where the walk ends, which makes it one that the
            // sub-planners and the primitives between them can often reach.
            var walked = start
            func step() -> Flat? {
                let open = primitives.filter { walked.satisfies($0.preconditions) && walked.applying($0.effects) != walked }
                guard let taken = open.randomElement(using: &generator) else { return nil }
                walked = walked.applying(taken.effects)
                return taken
            }
            func distinct(_ actions: [Flat]) -> [Flat] {
                var names: Set<String> = []
                return actions.filter { names.insert($0.name).inserted }
            }
            var subPlanners: [GOAPSubPlanner<Flat>] = []
            var between: [Flat] = []
            for _ in 0..<Int.random(in: 1...3, using: &generator) {
                let from = walked
                var stretch: [Flat] = []
                for _ in 0..<Int.random(in: 1...3, using: &generator) {
                    if let taken = step() { stretch.append(taken) }
                }
                let changed = (0..<facts).filter { walked.get($0) != from.get($0) }
                guard !changed.isEmpty else { continue }
                var promise = BooleanWorldState()
                for fact in changed.shuffled(using: &generator).prefix(Int.random(in: 1...2, using: &generator)) {
                    promise.set(fact, to: walked.get(fact)!)
                }
                var needs = BooleanWorldState()
                if Bool.random(using: &generator) {
                    let fact = Int.random(in: 0..<facts, using: &generator)
                    needs.set(fact, to: from.get(fact)!)
                }
                let more = primitives.filter { _ in Int.random(in: 0..<4, using: &generator) == 0 }
                var made = GOAPSubPlanner(
                    name: "s\(subPlanners.count)", cost: Int.random(in: 1...4, using: &generator),
                    preconditions: needs, effects: promise, children: distinct(stretch + more).map { .primitive($0) }
                )
                // Now and then inside another that promises the same.
                if Int.random(in: 0..<3, using: &generator) == 0 {
                    let others: [Task] = primitives.shuffled(using: &generator).prefix(2).map { .primitive($0) }
                    made = GOAPSubPlanner(
                        name: "o\(subPlanners.count)", cost: Int.random(in: 1...4, using: &generator),
                        preconditions: needs, effects: promise, children: others + [.subPlanner(made)]
                    )
                }
                subPlanners.append(made)
                if Bool.random(using: &generator), let taken = step() { between.append(taken) }
            }
            var goal = BooleanWorldState()
            let moved = (0..<facts).filter { walked.get($0) != start.get($0) }
            for fact in moved.shuffled(using: &generator).prefix(Int.random(in: 1...3, using: &generator)) {
                goal.set(fact, to: walked.get(fact)!)
            }
            // Now and then a fact more, which may be one too many: any fact,
            // or one that the walk changed, asked for as it was at the start
            // — it holds, nothing announces that it will not, and a sub-plan
            // may well undo it.
            switch Int.random(in: 0..<6, using: &generator) {
            case 0:
                goal.set(Int.random(in: 0..<facts, using: &generator), to: Bool.random(using: &generator))
            case 1, 2:
                if let fact = moved.filter({ goal.get($0) == nil }).randomElement(using: &generator) {
                    goal.set(fact, to: start.get(fact)!)
                }
            default:
                break
            }
            if goal.mask == 0 { goal.set(0, to: !start.get(0)!) }
            let loose = primitives.filter { _ in Int.random(in: 0..<4, using: &generator) == 0 }
            var tasks: [Task] = distinct(between + loose).map { .primitive($0) } + subPlanners.map { .subPlanner($0) }
            if trapped {
                // The trap: a sub-planner that promises fact 7 and whose one
                // child, in giving it, takes fact 8 away — which the action
                // the level above means to take next, for fact 9, cannot do
                // without. The level's plan is then wrong where it stands,
                // in the middle, and has to be found so. Every other time
                // there is a way to put fact 8 right and plan on.
                func state(_ pairs: (Int, Bool)...) -> BooleanWorldState {
                    var state = BooleanWorldState()
                    for (fact, value) in pairs { state.set(fact, to: value) }
                    return state
                }
                let child = Flat(name: "trap-child", cost: 1, preconditions: state(), effects: state((7, true), (8, false)))
                tasks.append(.subPlanner(GOAPSubPlanner(
                    name: "trap", cost: 1, preconditions: state(), effects: state((7, true)), children: [.primitive(child)]
                )))
                tasks.append(.primitive(Flat(
                    name: "after-trap", cost: 1, preconditions: state((7, true), (8, true)), effects: state((9, true))
                )))
                if Bool.random(using: &generator) {
                    tasks.append(.primitive(Flat(name: "mend", cost: 3, preconditions: state(), effects: state((8, true)))))
                }
                goal.set(9, to: true)
            }

            let planner = GOAPPlanner<BooleanWorldState>()
            let at = "case \(index)"
            let plain = planner.planHierarchically(from: start, goal: goal, tasks: tasks)
            let replanned = planner.planHierarchically(from: start, goal: goal, tasks: tasks, recovery: .replan(maxAttempts: 3))

            for (result, recovery) in [(plain, "no recovery"), (replanned, "recovery")] {
                if case .success(let plan) = result {
                    check(plan, from: start, reaching: goal, "\(at), \(recovery)")
                    // The primitives in a row are a plan of their own.
                    let flat = plan.flattened
                    XCTAssertEqual(flat.states.first, start, "\(at), \(recovery)")
                    XCTAssertEqual(flat.replayed(from: start)?.states, flat.states, "\(at), \(recovery)")
                    XCTAssertEqual(flat.states.last?.satisfies(goal), true, "\(at), \(recovery)")
                }
            }
            // A plan that needed no recovery is the plan recovery returns too.
            if case .success = plain { XCTAssertEqual(outcome(replanned), outcome(plain), at) }
            // The same call gives the same answer.
            XCTAssertEqual(outcome(planner.planHierarchically(from: start, goal: goal, tasks: tasks)), outcome(plain), at)

            // The same tasks with their children handed out by closures,
            // and the same list handed out by one: a level then gets its
            // tasks state by state, where a list is searched as it stands.
            // Every mixture of the two has to plan what the lists plan.
            func loosened(_ task: Task) -> Task {
                guard case .subPlanner(let subPlanner) = task else { return task }
                let children = subPlanner.subActions(in: start).map(loosened)
                return .subPlanner(GOAPSubPlanner(
                    name: subPlanner.name, cost: subPlanner.cost, preconditions: subPlanner.preconditions,
                    effects: subPlanner.effects, childrenFor: { _ in children }
                ))
            }
            let unlisted = tasks.map(loosened)
            for (recovery, expected, with) in [
                (GOAPHierarchyRecovery.none, plain, "no recovery"), (.replan(maxAttempts: 3), replanned, "recovery"),
            ] {
                let closuresBelow = planner.planHierarchically(from: start, goal: goal, tasks: unlisted, recovery: recovery)
                XCTAssertEqual(outcome(closuresBelow), outcome(expected), "\(at), \(with), children from closures")
                let closureAbove = planner.planHierarchically(
                    from: start, goal: goal, tasksFor: { _ in tasks }, recovery: recovery
                )
                XCTAssertEqual(outcome(closureAbove), outcome(expected), "\(at), \(with), tasks from a closure")
                let closuresThroughout = planner.planHierarchically(
                    from: start, goal: goal, tasksFor: { _ in unlisted }, recovery: recovery
                )
                XCTAssertEqual(outcome(closuresThroughout), outcome(expected), "\(at), \(with), closures throughout")
                if case .success(let plan) = closuresThroughout, case .success(let listed) = expected {
                    XCTAssertEqual(plan.flattened.states, listed.flattened.states, "\(at), \(with)")
                    XCTAssertEqual(plan.states, listed.states, "\(at), \(with)")
                }
            }

            // Through a cache: the same answers, the first time and again.
            var cache = GOAPSubPlanCache<Flat>()
            for round in 0..<2 {
                let cached = planner.planHierarchically(from: start, goal: goal, tasks: tasks, cache: &cache)
                XCTAssertEqual(outcome(cached), outcome(plain), "\(at), cached, round \(round)")
                let cachedReplanned = planner.planHierarchically(
                    from: start, goal: goal, tasks: tasks, recovery: .replan(maxAttempts: 3), cache: &cache
                )
                XCTAssertEqual(outcome(cachedReplanned), outcome(replanned), "\(at), cached with recovery, round \(round)")
            }
            // With a time to keep that is never reached: the same again.
            var timed = planner
            timed.setTimeBudget(.max / 2, clock: { 0 })
            timed.shouldStop = { false }
            XCTAssertEqual(outcome(timed.planHierarchically(from: start, goal: goal, tasks: tasks)), outcome(plain), "\(at), timed")

            switch (plain, replanned) {
            case (.success(let plan), _):
                plans += 1
                if plan.steps.count > 1 { severalSteps += 1 }
                if plan.steps.contains(where: { if case .subPlan(_, let inner) = $0 { return inner.steps.contains { if case .subPlan = $0 { return true } else { return false } } } else { return false } }) {
                    nested += 1
                }
            case (.failure(let error), .success):
                recovered += 1
                if case .inconsistent(let after, _) = error {
                    inconsistent += 1
                    if after == "trap" { sprung += 1 }
                }
            case (.failure(let error), .failure):
                failed += 1
                if case .inconsistent(let after, _) = error {
                    inconsistent += 1
                    if after == "trap" { sprung += 1 }
                }
            }
        }
        fuzz.finish()
        if fuzz.isStandard {
            XCTAssertGreaterThan(plans, 600)
            XCTAssertGreaterThan(severalSteps, 220)
            XCTAssertGreaterThan(nested, 110)
            XCTAssertGreaterThan(failed, 400)
            // A sub-plan that left the world other than its sub-planner
            // promised — the trap among them, sprung in the middle of a
            // level's plan — and a plan found all the same by planning again.
            XCTAssertGreaterThan(inconsistent, 100)
            XCTAssertGreaterThan(sprung, 90)
            XCTAssertGreaterThan(recovered, 60)
        }
    }
}
