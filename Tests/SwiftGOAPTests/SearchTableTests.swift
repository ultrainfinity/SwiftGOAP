import XCTest
@testable import SwiftGOAP

/// The search numbers the states it reaches and keeps one table of its own
/// (`GOAPSearchTable`) where it used to keep three of the standard library's.
/// These tests hold it to what it did before: the search as it was is kept in
/// `Support/ReferencePlanner.swift`, and on problems drawn at random from a
/// fixed seed the two have to agree on everything a caller can see.
///
/// The rest is about the table itself: that it finds what it holds whatever
/// the hash is like, that it lets go of every state when the search is over,
/// and that the hashes the two built-in states give it are fit for it.
final class SearchTableTests: XCTestCase {
    typealias Generator = PropertyBasedTests.SplitMix64

    // MARK: - Comparing two searches

    /// Everything a caller can see of a search.
    struct Outcome<State: WorldState>: Equatable {
        var plan: [String]?
        var planStates: [State]?
        var failure: GOAPSearchFailure?
        var cost: Int?
        var statistics: GOAPSearchStatistics
        var closest: [String]
        var closestStates: [State]
        var remainingDistance: Int
        var inapplicableActions: [String]

        init<Action: GOAPAction>(_ report: GOAPSearchReport<Action>) where Action.State == State {
            plan = report.plan?.actions.map(\.name)
            planStates = report.plan?.states
            failure = report.failure
            cost = report.plan?.totalCost
            statistics = report.statistics
            closest = report.closest.actions.map(\.name)
            closestStates = report.closest.states
            remainingDistance = report.remainingDistance
            inapplicableActions = report.inapplicableActions
        }
    }

    /// What the draws have covered, so that a generator gone soft is noticed.
    struct Coverage {
        var plans = 0
        var unreachable = 0
        var gaveUp = 0
        var reopened = 0
        var mostStates = 0

        mutating func note(_ statistics: GOAPSearchStatistics, _ failure: GOAPSearchFailure?, steps: Int?) {
            switch failure {
            case nil: if let steps, steps > 0 { plans += 1 }
            case .unreachable?: unreachable += 1
            case .nodeLimitReached?, .timeLimitReached?, .cancelled?: gaveUp += 1
            }
            reopened += statistics.reopenedNodes
            mostStates = max(mostStates, statistics.reachedStates)
        }
    }

    // MARK: - Random problems over yes-or-no facts

    /// An action whose cost depends on the state it is taken in.
    struct Priced<State: WorldState>: GOAPAction {
        var name: String
        var cost: Int
        var preconditions: State.Conditions
        var effects: State.Effects
        /// Added to `cost` in the states `surcharged` picks out.
        var surcharge: Int
        var surcharged: @Sendable (State) -> Bool

        var minimumCost: Int { cost }
        func cost(in state: State) -> Int { surcharged(state) ? cost + surcharge : cost }
    }

    struct BooleanProblem {
        struct Step {
            var name: String
            var cost: Int
            var needs: BooleanWorldState
            var gives: BooleanWorldState
            var surcharge: Int
            var surchargedWhere: BooleanWorldState
        }

        var start: BooleanWorldState
        var goal: BooleanWorldState
        var steps: [Step]
        var maxNodes: Int

        /// The problem on a state type that wraps `BooleanWorldState`.
        func actions<State: WorldState>(
            wrap: @escaping @Sendable (BooleanWorldState) -> State.Conditions,
            effects: @escaping @Sendable (BooleanWorldState) -> State.Effects,
            holds: @escaping @Sendable (State, BooleanWorldState) -> Bool
        ) -> [Priced<State>] {
            steps.map { step in
                Priced(
                    name: step.name, cost: step.cost,
                    preconditions: wrap(step.needs), effects: effects(step.gives),
                    surcharge: step.surcharge,
                    surcharged: { holds($0, step.surchargedWhere) }
                )
            }
        }

        var actions: [Priced<BooleanWorldState>] {
            actions(wrap: { $0 }, effects: { $0 }, holds: { $0.satisfies($1) })
        }
    }

    static func partial(facts: Int, upTo most: Int, _ generator: inout Generator) -> BooleanWorldState {
        var state = BooleanWorldState()
        for _ in 0..<Int.random(in: 0...most, using: &generator) {
            state.set(Int.random(in: 0..<facts, using: &generator), to: Bool.random(using: &generator))
        }
        return state
    }

    /// Problems of four kinds. One in five is a `misleadingProblem`. Of the
    /// rest: a dozen facts with actions that ask for
    /// little, so that most of the 4096 states are reached; ten facts at the
    /// top of the word; and a handful of facts, as most domains have. Costs
    /// range widely and an action can settle several facts of the goal at
    /// once, which is what makes a search find a cheaper way to a state it
    /// had finished with.
    static func booleanProblem(_ index: Int, _ generator: inout Generator) -> BooleanProblem {
        if index % 5 == 4 { return misleadingProblem(&generator) }
        let facts: Int
        let actionCount: Int
        let maxNodes: Int
        let shift: Int
        let needs: Int
        switch index % 4 {
        case 0:
            facts = 12
            actionCount = Int.random(in: 16...28, using: &generator)
            maxNodes = Bool.random(using: &generator) ? 6_000 : 150
            shift = 0
            needs = 1
        case 1:
            facts = 10
            actionCount = Int.random(in: 8...18, using: &generator)
            maxNodes = Bool.random(using: &generator) ? 2_000 : 40
            shift = 54
            needs = 2
        default:
            facts = 8
            actionCount = Int.random(in: 2...10, using: &generator)
            maxNodes = Bool.random(using: &generator) ? 2_000 : 10
            shift = Int.random(in: 0...3, using: &generator) * 16
            needs = 2
        }
        func moved(_ state: BooleanWorldState) -> BooleanWorldState {
            BooleanWorldState(bits: state.bits << UInt64(shift), mask: state.mask << UInt64(shift))
        }

        var start = BooleanWorldState()
        for fact in 0..<facts { start.set(fact, to: Bool.random(using: &generator)) }
        var steps: [BooleanProblem.Step] = []
        for number in 0..<actionCount {
            steps.append(BooleanProblem.Step(
                // Now and then two actions of one name, which a report lists once.
                name: number % 7 == 6 ? "a\(number - 1)" : "a\(number)",
                cost: Int.random(in: 1...12, using: &generator),
                needs: moved(partial(facts: facts, upTo: needs, &generator)),
                gives: moved(partial(facts: facts, upTo: 4, &generator)),
                surcharge: Int.random(in: 0...9, using: &generator),
                surchargedWhere: moved(partial(facts: facts, upTo: 1, &generator))
            ))
        }
        return BooleanProblem(
            start: moved(start),
            goal: moved(partial(facts: facts, upTo: 6, &generator)),
            steps: steps,
            maxNodes: maxNodes
        )
    }

    /// A problem in which the count of facts still wrong misleads: wide
    /// actions put several facts of the goal right at once, cheaply, but only
    /// from states in which other facts of it are wrong. A search goes by
    /// narrow, dear actions first, finishes with states on the way, and then
    /// finds them again more cheaply through a wide one.
    static func misleadingProblem(_ generator: inout Generator) -> BooleanProblem {
        let facts = 10
        var goal = BooleanWorldState()
        var start = BooleanWorldState()
        for fact in 0..<facts {
            let wanted = Bool.random(using: &generator)
            goal.set(fact, to: wanted)
            // Mostly wrong to begin with.
            start.set(fact, to: Int.random(in: 0..<4, using: &generator) == 0 ? wanted : !wanted)
        }

        var steps: [BooleanProblem.Step] = []
        func add(_ kind: String, cost: ClosedRange<Int>, wrong: Int, right: Int, undone: Int) {
            var needs = BooleanWorldState()
            var gives = BooleanWorldState()
            for _ in 0..<wrong {
                let fact = Int.random(in: 0..<facts, using: &generator)
                needs.set(fact, to: !goal.get(fact)!)
            }
            for _ in 0..<right {
                let fact = Int.random(in: 0..<facts, using: &generator)
                gives.set(fact, to: goal.get(fact)!)
            }
            for _ in 0..<undone {
                let fact = Int.random(in: 0..<facts, using: &generator)
                if gives.get(fact) == nil { gives.set(fact, to: !goal.get(fact)!) }
            }
            steps.append(BooleanProblem.Step(
                name: "\(kind)\(steps.count)", cost: Int.random(in: cost, using: &generator),
                needs: needs, gives: gives, surcharge: 0, surchargedWhere: BooleanWorldState()
            ))
        }
        for _ in 0..<Int.random(in: 6...10, using: &generator) { add("narrow", cost: 4...9, wrong: 0, right: 1, undone: 0) }
        for _ in 0..<Int.random(in: 3...6, using: &generator) { add("wide", cost: 1...2, wrong: 2, right: 4, undone: 1) }
        for _ in 0..<Int.random(in: 2...5, using: &generator) { add("back", cost: 1...2, wrong: 0, right: 0, undone: 2) }
        steps.shuffle(using: &generator)

        return BooleanProblem(start: start, goal: goal, steps: steps, maxNodes: 3_000)
    }

    func testRandomProblemsGetTheSameAnswersAsBefore() {
        let fuzz = Fuzz(self, seed: 0x7AB1E_0F_57A7E5, cases: 600)
        var generator = fuzz.generator
        var coverage = Coverage()

        for index in 0..<fuzz.cases {
            fuzz.begin(index)
            let problem = Self.booleanProblem(index, &generator)
            let actions = problem.actions
            let planner = GOAPPlanner<BooleanWorldState>(maxNodes: problem.maxNodes)

            let expected = Outcome(ReferencePlanner.search(
                from: problem.start, goal: problem.goal, maxNodes: problem.maxNodes, actionsFor: { _ in actions }
            ))
            let found = Outcome(planner.search(from: problem.start, goal: problem.goal, actions: actions))
            XCTAssertEqual(found, expected, "problem \(index), actions as an array")

            let generated = Outcome(planner.search(from: problem.start, goal: problem.goal, actionsFor: { _ in actions }))
            XCTAssertEqual(generated, expected, "problem \(index), actions from a closure")

            // `plan` is the same search without the bookkeeping by name.
            let plan = planner.plan(from: problem.start, goal: problem.goal, actions: actions)
            XCTAssertEqual(plan?.actions.map(\.name), expected.plan, "problem \(index), plan")
            XCTAssertEqual(plan?.states, expected.planStates, "problem \(index), plan")
            let planGenerated = planner.plan(from: problem.start, goal: problem.goal, actionsFor: { _ in actions })
            XCTAssertEqual(planGenerated?.actions.map(\.name), expected.plan, "problem \(index), plan from a closure")
            XCTAssertEqual(planGenerated?.states, expected.planStates, "problem \(index), plan from a closure")

            coverage.note(expected.statistics, expected.failure, steps: expected.plan?.count)
        }
        fuzz.finish()
        if fuzz.isStandard {
            // All three endings, paths that were improved on after the fact, and
            // searches big enough to make the table grow several times over. The
            // floors are far below what this seed gives.
            XCTAssertGreaterThan(coverage.plans, 100)
            XCTAssertGreaterThan(coverage.unreachable, 100)
            XCTAssertGreaterThan(coverage.gaveUp, 15)
            XCTAssertGreaterThan(coverage.reopened, 50)
            XCTAssertGreaterThan(coverage.mostStates, 600)
        }
    }

    /// `inapplicableActions` goes by name, however the search keeps track:
    /// a name is listed once, and not at all if any action of that name
    /// applied anywhere.
    func testActionsThatNeverAppliedAreListedOnceByNameInTheOrderOffered() {
        func action(_ name: String, needs: [(Int, Bool)], gives: [(Int, Bool)]) -> BasicAction<BooleanWorldState> {
            BasicAction(name: name, preconditions: .facts(needs), effects: .facts(gives))
        }
        let start = BooleanWorldState.facts([(0, false), (1, false), (2, false), (3, false)])
        let goal = BooleanWorldState.facts([(2, true)])
        let actions = [
            action("locked", needs: [(3, true)], gives: [(2, true)]),
            action("twice", needs: [(3, true)], gives: [(1, true)]),
            action("step", needs: [], gives: [(0, true)]),
            action("twice", needs: [(0, true)], gives: [(1, true)]),
            action("never", needs: [(3, true)], gives: [(0, false)]),
            action("locked", needs: [(3, true), (1, true)], gives: [(2, true)]),
            action("never", needs: [(3, true)], gives: [(1, false)]),
        ]
        let planner = GOAPPlanner<BooleanWorldState>()

        let fixed = planner.search(from: start, goal: goal, actions: actions)
        XCTAssertEqual(fixed.failure, .unreachable)
        XCTAssertEqual(fixed.inapplicableActions, ["locked", "never"])

        let generated = planner.search(from: start, goal: goal, actionsFor: { _ in actions })
        XCTAssertEqual(generated.inapplicableActions, ["locked", "never"])
        let reference = ReferencePlanner.search(from: start, goal: goal, maxNodes: 10_000, actionsFor: { _ in actions })
        XCTAssertEqual(reference.inapplicableActions, ["locked", "never"])

        // A search that expands nothing has been offered nothing.
        let none = GOAPPlanner<BooleanWorldState>(maxNodes: 0)
        XCTAssertEqual(none.search(from: start, goal: goal, actions: actions).inapplicableActions, [])
        XCTAssertEqual(none.search(from: start, goal: goal, actionsFor: { _ in actions }).inapplicableActions, [])
        // And one that needs no search at all.
        XCTAssertEqual(planner.search(from: start, goal: .facts([(0, false)]), actions: actions).inapplicableActions, [])
    }

    /// `Int.max` is what a state not reached costs, so a path of that cost
    /// reaches nothing: the step is passed over, as it always was.
    func testAStepThatCostsIntMaxLeadsNowhere() {
        func action(_ name: String, cost: Int, gives: [(Int, Bool)]) -> BasicAction<BooleanWorldState> {
            BasicAction(name: name, cost: cost, preconditions: .facts([(1, false)]), effects: .facts(gives))
        }
        let start = BooleanWorldState.facts([(0, false), (1, false), (2, false)])
        let goal = BooleanWorldState.facts([(0, true)])
        let planner = GOAPPlanner<BooleanWorldState>()

        // Beside a step that can be taken.
        let both = [action("never", cost: .max, gives: [(2, true)]), action("go", cost: 1, gives: [(0, true), (1, true)])]
        let found = planner.search(from: start, goal: goal, actions: both)
        XCTAssertEqual(found.plan?.actions.map(\.name), ["go"])
        XCTAssertEqual(
            Outcome(found),
            Outcome(ReferencePlanner.search(from: start, goal: goal, maxNodes: 10_000, actionsFor: { _ in both }))
        )
        XCTAssertEqual(Outcome(planner.search(from: start, goal: goal, actionsFor: { _ in both })), Outcome(found))

        // And as the only way to the goal, which is then out of reach.
        let only = [action("never", cost: .max, gives: [(0, true)])]
        let none = planner.search(from: start, goal: goal, actions: only)
        XCTAssertEqual(none.failure, .unreachable)
        XCTAssertEqual(none.statistics.reachedStates, 1)
        XCTAssertEqual(
            Outcome(none),
            Outcome(ReferencePlanner.search(from: start, goal: goal, maxNodes: 10_000, actionsFor: { _ in only }))
        )
        XCTAssertNil(planner.plan(from: start, goal: goal, actions: only))
    }

    /// A state that carries something its `==` leaves out: which action made it.
    struct Stamped: WorldState {
        struct Stamp: Sendable {
            var facts: BooleanWorldState
            var mark: Int
        }

        var inner: BooleanWorldState
        var mark: Int

        func satisfies(_ conditions: BooleanWorldState) -> Bool { inner.satisfies(conditions) }
        func applying(_ effects: Stamp) -> Stamped { Stamped(inner: inner.applying(effects.facts), mark: effects.mark) }
        func heuristicDistance(to conditions: BooleanWorldState) -> Int { inner.heuristicDistance(to: conditions) }

        static func == (lhs: Stamped, rhs: Stamped) -> Bool { lhs.inner == rhs.inner }
        func hash(into hasher: inout Hasher) { hasher.combine(inner) }
    }

    /// Two paths reach the same state, the dearer one first. The plan goes by
    /// the cheaper, and shows the state as the cheaper path's step made it.
    func testAStateReachedAgainMoreCheaplyIsShownAsTheCheaperPathMadeIt() {
        func action(_ name: String, cost: Int, needs: [(Int, Bool)], gives: [(Int, Bool)], mark: Int) -> BasicAction<Stamped> {
            BasicAction(
                name: name, cost: cost, preconditions: .facts(needs),
                effects: Stamped.Stamp(facts: .facts(gives), mark: mark)
            )
        }
        // Facts: 0 at the ford, 1 across, 2 home.
        let start = Stamped(inner: .facts([(0, false), (1, false), (2, false)]), mark: 0)
        let goal = BooleanWorldState.facts([(2, true)])
        let actions = [
            action("swim", cost: 10, needs: [(0, false), (1, false)], gives: [(1, true)], mark: 1),
            action("walk to the ford", cost: 1, needs: [(0, false), (1, false)], gives: [(0, true)], mark: 2),
            action("wade", cost: 1, needs: [(0, true), (1, false)], gives: [(0, false), (1, true)], mark: 3),
            action("go home", cost: 1, needs: [(1, true)], gives: [(2, true)], mark: 4),
        ]

        let report = GOAPPlanner<Stamped>().search(from: start, goal: goal, actions: actions)
        XCTAssertEqual(report.plan?.actions.map(\.name), ["walk to the ford", "wade", "go home"])
        XCTAssertEqual(report.plan?.states.map(\.mark), [0, 2, 3, 4])

        let reference = ReferencePlanner.search(from: start, goal: goal, maxNodes: 10_000, actionsFor: { _ in actions })
        XCTAssertEqual(reference.plan?.states.map(\.mark), [0, 2, 3, 4])
        XCTAssertEqual(report.statistics, reference.statistics)

        let generated = GOAPPlanner<Stamped>().plan(from: start, goal: goal, actionsFor: { _ in actions })
        XCTAssertEqual(generated?.states.map(\.mark), [0, 2, 3, 4])
    }

    /// The actions a state is offered are built for that state: only those
    /// that apply there, in an order that depends on the state, so that an
    /// action's place in its list says nothing about it elsewhere.
    func testListsBuiltForEachStateGetTheSameAnswersAsBefore() {
        let fuzz = Fuzz(self, seed: 0x115_75_0F_AC7105, cases: 400)
        var generator = fuzz.generator
        var coverage = Coverage()

        for index in 0..<fuzz.cases {
            fuzz.begin(index)
            let problem = Self.booleanProblem(index, &generator)
            let actions = problem.actions
            let offer: (BooleanWorldState) -> [Priced<BooleanWorldState>] = { state in
                var list = actions.filter { state.satisfies($0.preconditions) }
                // Something that never applies, so that some lists lead nowhere.
                if state.bits.nonzeroBitCount % 3 == 0, let odd = actions.first(where: { !state.satisfies($0.preconditions) }) {
                    list.append(odd)
                }
                if state.bits.nonzeroBitCount % 2 == 1 { list.reverse() }
                return list
            }

            let expected = Outcome(ReferencePlanner.search(
                from: problem.start, goal: problem.goal, maxNodes: problem.maxNodes, actionsFor: offer
            ))
            let found = Outcome(GOAPPlanner<BooleanWorldState>(maxNodes: problem.maxNodes)
                .search(from: problem.start, goal: problem.goal, actionsFor: offer))
            XCTAssertEqual(found, expected, "problem \(index)")
            coverage.note(expected.statistics, expected.failure, steps: expected.plan?.count)
        }
        fuzz.finish()
        if fuzz.isStandard {
            XCTAssertGreaterThan(coverage.plans, 60)
            XCTAssertGreaterThan(coverage.unreachable, 60)
            XCTAssertGreaterThan(coverage.gaveUp, 8)
            XCTAssertGreaterThan(coverage.reopened, 20)
        }
    }

    /// A closure may answer differently each time it is asked, even about the
    /// same state. The plan still has to be one that works: every step taken
    /// from the list its state was offered at the time.
    func testAListThatChangesBetweenCallsStillGivesAPlanThatHolds() {
        let fuzz = Fuzz(self, seed: 0xF1C_C1E, cases: 300)
        var generator = fuzz.generator
        var plans = 0

        for index in 0..<fuzz.cases {
            fuzz.begin(index)
            let problem = Self.booleanProblem(index, &generator)
            let actions = problem.actions

            // The same sequence of answers for each of the two searches.
            func changing() -> (BooleanWorldState) -> [Priced<BooleanWorldState>] {
                var calls = 0
                return { _ in
                    calls += 1
                    let turn = calls % actions.count
                    var list = Array(actions[turn...] + actions[..<turn])
                    for place in list.indices { list[place].name += " (call \(calls))" }
                    return list
                }
            }

            let expected = Outcome(ReferencePlanner.search(
                from: problem.start, goal: problem.goal, maxNodes: problem.maxNodes, actionsFor: changing()
            ))
            let report = GOAPPlanner<BooleanWorldState>(maxNodes: problem.maxNodes)
                .search(from: problem.start, goal: problem.goal, actionsFor: changing())
            XCTAssertEqual(Outcome(report), expected, "problem \(index)")

            // And on its own terms, whatever the reference says.
            for path in [report.plan, report.closest].compactMap({ $0 }) {
                XCTAssertEqual(path.states.count, path.actions.count + 1, "problem \(index)")
                for (step, action) in path.actions.enumerated() {
                    XCTAssertTrue(path.states[step].satisfies(action.preconditions), "problem \(index), step \(step)")
                    XCTAssertEqual(path.states[step].applying(action.effects), path.states[step + 1], "problem \(index), step \(step)")
                }
            }
            if let plan = report.plan, !plan.isEmpty {
                XCTAssertTrue(plan.states[plan.states.count - 1].satisfies(problem.goal), "problem \(index)")
                plans += 1
            }
        }
        fuzz.finish()
        if fuzz.isStandard {
            XCTAssertGreaterThan(plans, 50)
        }
    }

    func testRandomProblemsOverMixedFactsGetTheSameAnswersAsBefore() {
        let fuzz = Fuzz(self, seed: 0x51C4_D1FF_0002, cases: 240)
        var generator = fuzz.generator
        var coverage = Coverage()

        for index in 0..<fuzz.cases {
            fuzz.begin(index)
            let problem = MixedProblem.random(&generator).library
            let maxNodes = index % 2 == 0 ? 300 : 1_200

            let expected = Outcome(ReferencePlanner.search(
                from: problem.start, goal: problem.goal, maxNodes: maxNodes, actionsFor: { _ in problem.actions }
            ))
            let planner = GOAPPlanner<RichWorldState<MixedFact>>(maxNodes: maxNodes)
            XCTAssertEqual(
                Outcome(planner.search(from: problem.start, goal: problem.goal, actions: problem.actions)),
                expected, "problem \(index), actions as an array"
            )
            XCTAssertEqual(
                Outcome(planner.search(from: problem.start, goal: problem.goal, actionsFor: { _ in problem.actions })),
                expected, "problem \(index), actions from a closure"
            )
            coverage.note(expected.statistics, expected.failure, steps: expected.plan?.count)
        }
        fuzz.finish()
        if fuzz.isStandard {
            XCTAssertGreaterThan(coverage.plans, 25)
            XCTAssertGreaterThan(coverage.unreachable, 10)
            XCTAssertGreaterThan(coverage.gaveUp, 10)
            XCTAssertGreaterThan(coverage.mostStates, 1_000)
        }
    }

    // MARK: - Whatever the hash is like

    /// A way of hashing a `BooleanWorldState` for the table.
    protocol Hashing {
        static func hash(_ state: BooleanWorldState) -> UInt64
    }

    /// Every state the same: the table is one long run, and only `==` tells
    /// states apart.
    enum AllTheSame: Hashing {
        static func hash(_ state: BooleanWorldState) -> UInt64 { 0 }
    }
    /// Two values, so half of all states collide in full.
    enum OneBit: Hashing {
        static func hash(_ state: BooleanWorldState) -> UInt64 { UInt64(state.bits.nonzeroBitCount & 1) }
    }
    /// The words as they are: nothing mixed, and facts above the 32nd only in
    /// the high half.
    enum Unmixed: Hashing {
        static func hash(_ state: BooleanWorldState) -> UInt64 { state.bits ^ state.mask }
    }
    /// Only the top four bits vary.
    enum TopBitsOnly: Hashing {
        static func hash(_ state: BooleanWorldState) -> UInt64 { (state.bits ^ (state.bits >> 17)) << 60 }
    }
    /// Only the high half varies.
    enum HighHalfOnly: Hashing {
        static func hash(_ state: BooleanWorldState) -> UInt64 { state.bits << 40 }
    }
    /// As a 32-bit platform's `hashValue` reaches the table: sign-extended.
    enum ThirtyTwoBits: Hashing {
        static func hash(_ state: BooleanWorldState) -> UInt64 {
            UInt64(truncatingIfNeeded: Int32(truncatingIfNeeded: state.hashValue))
        }
    }

    /// A `BooleanWorldState` hashed for the table as `Choice` says.
    struct Rehashed<Choice: Hashing>: WorldState {
        var inner: BooleanWorldState

        func satisfies(_ conditions: BooleanWorldState) -> Bool { inner.satisfies(conditions) }
        func applying(_ effects: BooleanWorldState) -> Rehashed { Rehashed(inner: inner.applying(effects)) }
        func heuristicDistance(to conditions: BooleanWorldState) -> Int { inner.heuristicDistance(to: conditions) }

        static func == (lhs: Rehashed, rhs: Rehashed) -> Bool { lhs.inner == rhs.inner }
        func hash(into hasher: inout Hasher) { hasher.combine(inner) }
        var searchHash: UInt64 { Choice.hash(inner) }
    }

    /// A state that says nothing about `searchHash` and gets the default.
    struct Plain: WorldState {
        var inner: BooleanWorldState

        func satisfies(_ conditions: BooleanWorldState) -> Bool { inner.satisfies(conditions) }
        func applying(_ effects: BooleanWorldState) -> Plain { Plain(inner: inner.applying(effects)) }
        func heuristicDistance(to conditions: BooleanWorldState) -> Int { inner.heuristicDistance(to: conditions) }
    }

    func testTheDefaultSearchHashIsTheHashValue() {
        let state = Plain(inner: BooleanWorldState(bits: 0b1011, mask: 0xFF))
        XCTAssertEqual(state.searchHash, UInt64(truncatingIfNeeded: state.hashValue))
    }

    private func checkSameSearches<State: WorldState>(
        problems: Int,
        seed: UInt64,
        wrap: @escaping @Sendable (BooleanWorldState) -> State,
        unwrap: @escaping @Sendable (State) -> BooleanWorldState,
        file: StaticString = #filePath,
        line: UInt = #line
    ) where State.Conditions == BooleanWorldState, State.Effects == BooleanWorldState {
        var generator = Generator(state: seed)
        var mostStates = 0
        for index in 0..<problems {
            let problem = Self.booleanProblem(index, &generator)
            let plain = problem.actions
            let expected = Outcome(ReferencePlanner.search(
                from: problem.start, goal: problem.goal, maxNodes: problem.maxNodes, actionsFor: { _ in plain }
            ))

            let actions: [Priced<State>] = problem.actions(
                wrap: { $0 }, effects: { $0 }, holds: { unwrap($0).satisfies($1) }
            )
            let report = GOAPPlanner<State>(maxNodes: problem.maxNodes)
                .search(from: wrap(problem.start), goal: problem.goal, actions: actions)
            let found = Outcome(report)

            XCTAssertEqual(found.plan, expected.plan, "problem \(index)", file: file, line: line)
            XCTAssertEqual(found.planStates?.map(unwrap), expected.planStates, "problem \(index)", file: file, line: line)
            XCTAssertEqual(found.failure, expected.failure, "problem \(index)", file: file, line: line)
            XCTAssertEqual(found.cost, expected.cost, "problem \(index)", file: file, line: line)
            XCTAssertEqual(found.statistics, expected.statistics, "problem \(index)", file: file, line: line)
            XCTAssertEqual(found.closest, expected.closest, "problem \(index)", file: file, line: line)
            XCTAssertEqual(found.closestStates.map(unwrap), expected.closestStates, "problem \(index)", file: file, line: line)
            XCTAssertEqual(found.remainingDistance, expected.remainingDistance, "problem \(index)", file: file, line: line)
            XCTAssertEqual(found.inapplicableActions, expected.inapplicableActions, "problem \(index)", file: file, line: line)
            mostStates = max(mostStates, expected.statistics.reachedStates)
        }
        // Enough for the table to have grown a few times over.
        XCTAssertGreaterThan(mostStates, 150, file: file, line: line)
    }

    func testAStateWithTheDefaultHashGetsTheSameSearches() {
        checkSameSearches(problems: 200, seed: 0xDEFA017, wrap: { Plain(inner: $0) }, unwrap: \.inner)
    }

    func testAHashThatIsTheSameForEveryStateGetsTheSameSearches() {
        // Fewer: every lookup walks every state reached.
        checkSameSearches(problems: 60, seed: 0xA11_5A3E, wrap: { Rehashed<AllTheSame>(inner: $0) }, unwrap: \.inner)
    }

    func testAHashOfOneBitGetsTheSameSearches() {
        checkSameSearches(problems: 60, seed: 0x0_1B17, wrap: { Rehashed<OneBit>(inner: $0) }, unwrap: \.inner)
    }

    func testAHashThatMixesNothingGetsTheSameSearches() {
        checkSameSearches(problems: 200, seed: 0x0_2A3, wrap: { Rehashed<Unmixed>(inner: $0) }, unwrap: \.inner)
    }

    func testAHashThatVariesOnlyAtTheTopGetsTheSameSearches() {
        checkSameSearches(problems: 60, seed: 0x70_9B175, wrap: { Rehashed<TopBitsOnly>(inner: $0) }, unwrap: \.inner)
    }

    func testAHashOfThirtyTwoBitsGetsTheSameSearches() {
        checkSameSearches(problems: 200, seed: 0x32_B175, wrap: { Rehashed<ThirtyTwoBits>(inner: $0) }, unwrap: \.inner)
    }

    // MARK: - The table by itself

    private func fill<State: WorldState>(
        _ table: inout GOAPSearchTable<State>,
        with states: [State],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for (number, state) in states.enumerated() {
            let tag = GOAPSearchTable<State>.tag(of: state)
            let found = table.find(state, tag: tag)
            if number == 0 {
                XCTAssertEqual(found, 0, "the start is node 0", file: file, line: line)
                continue
            }
            XCTAssertLessThan(found, 0, "state \(number) is new", file: file, line: line)
            table.append(
                GOAPSearchNode(state: state, cost: number, parent: 0, list: 0, action: 0), tag: tag, slot: -1 - found
            )
        }
    }

    func testTheTableFindsEveryStateItHoldsAndNoOther() {
        // Distinct, and nothing like evenly spread: every other bit pattern
        // of a counter, moved to the top of the word for a third of them.
        let states: [BooleanWorldState] = (0..<40_000).map { number in
            let bits = UInt64(number) &* 2 &+ 1
            return BooleanWorldState(bits: number % 3 == 0 ? bits << 40 : bits, mask: .max)
        }
        var table = GOAPSearchTable(start: states[0])
        defer { table.deallocate() }
        fill(&table, with: states)

        XCTAssertEqual(table.count, states.count)
        // Room doubles from 16, and the table grows on reaching it.
        XCTAssertEqual(table.capacity, 65_536)
        for (number, state) in states.enumerated() {
            let found = table.find(state, tag: GOAPSearchTable<BooleanWorldState>.tag(of: state))
            XCTAssertEqual(found, number)
            if found >= 0 {
                XCTAssertEqual(table.nodes[found].state, state)
                XCTAssertEqual(table.nodes[found].cost, number)
            }
        }
        // Every entry sits at, or just after, the slot its hash names: on
        // average under one slot away in a table half full. An entry far from
        // home means entries were put back in the wrong places as it grew.
        let slotCount = table.capacity * 2
        var entries = 0
        var away = 0
        for slot in 0..<slotCount where table.slots[slot] != 0 {
            let home = Int((table.slots[slot] >> 32) >> table.shift)
            entries += 1
            away += (slot - home + slotCount) % slotCount
        }
        XCTAssertEqual(entries, states.count)
        XCTAssertLessThan(Double(away) / Double(entries), 1.0)

        for number in 0..<10_000 {
            // Even counters were never put in; neither was anything with a gap in its mask.
            let absent = BooleanWorldState(bits: UInt64(number) &* 2, mask: .max)
            XCTAssertLessThan(table.find(absent, tag: GOAPSearchTable<BooleanWorldState>.tag(of: absent)), 0)
            let partial = BooleanWorldState(bits: UInt64(number) &* 2 &+ 1, mask: .max >> 1)
            XCTAssertLessThan(table.find(partial, tag: GOAPSearchTable<BooleanWorldState>.tag(of: partial)), 0)
        }
    }

    func testTheTableTellsStatesApartWhenTheirHashesDoNot() {
        let states = (0..<700).map { Rehashed<AllTheSame>(inner: BooleanWorldState(bits: UInt64($0), mask: 0xFFFF)) }
        var table = GOAPSearchTable(start: states[0])
        defer { table.deallocate() }
        fill(&table, with: states)

        XCTAssertEqual(table.count, 700)
        for (number, state) in states.enumerated() {
            XCTAssertEqual(table.find(state, tag: GOAPSearchTable<Rehashed<AllTheSame>>.tag(of: state)), number)
        }
        let absent = Rehashed<AllTheSame>(inner: BooleanWorldState(bits: 700, mask: 0xFFFF))
        XCTAssertLessThan(table.find(absent, tag: GOAPSearchTable<Rehashed<AllTheSame>>.tag(of: absent)), 0)
    }

    // MARK: - What the table holds, it lets go of

    /// Counts the objects alive that were made against it.
    final class Ledger: @unchecked Sendable {
        var alive = 0
        var made = 0
    }

    final class Token: @unchecked Sendable {
        let ledger: Ledger
        init(_ ledger: Ledger) {
            self.ledger = ledger
            ledger.alive += 1
            ledger.made += 1
        }
        deinit { ledger.alive -= 1 }
    }

    /// A state that owns an object, as `RichWorldState` owns its storage:
    /// every state a search makes has one of its own.
    struct Owning: WorldState {
        var inner: BooleanWorldState
        var token: Token

        func satisfies(_ conditions: BooleanWorldState) -> Bool { inner.satisfies(conditions) }
        func applying(_ effects: BooleanWorldState) -> Owning {
            Owning(inner: inner.applying(effects), token: Token(token.ledger))
        }
        func heuristicDistance(to conditions: BooleanWorldState) -> Int { inner.heuristicDistance(to: conditions) }

        static func == (lhs: Owning, rhs: Owning) -> Bool { lhs.inner == rhs.inner }
        func hash(into hasher: inout Hasher) { hasher.combine(inner) }
    }

    /// An action that owns an object too, for the lists a closure hands over.
    struct OwningAction: GOAPAction {
        typealias State = Owning

        var name: String
        var cost: Int
        var preconditions: BooleanWorldState
        var effects: BooleanWorldState
        var token: Token
    }

    func testASearchLetsGoOfEveryStateAndEveryListOfActions() {
        var generator = Generator(state: 0x1ED6E2)
        var endings: Set<String> = []
        var mostMade = 0

        for index in 0..<240 {
            let problem = Self.booleanProblem(index, &generator)
            let states = Ledger()
            let lists = Ledger()

            do {
                let start = Owning(inner: problem.start, token: Token(states))
                let planner = GOAPPlanner<Owning>(maxNodes: problem.maxNodes)
                let fixed = problem.steps.map {
                    OwningAction(name: $0.name, cost: $0.cost, preconditions: $0.needs, effects: $0.gives, token: Token(lists))
                }

                let report: GOAPSearchReport<OwningAction>
                switch index % 3 {
                case 0:
                    report = planner.search(from: start, goal: problem.goal, actions: fixed)
                case 1:
                    // A new list, of new actions, for every state expanded.
                    report = planner.search(from: start, goal: problem.goal, actionsFor: { _ in
                        problem.steps.map {
                            OwningAction(
                                name: $0.name, cost: $0.cost, preconditions: $0.needs, effects: $0.gives,
                                token: Token(lists)
                            )
                        }
                    })
                default:
                    report = GOAPSearchReport(
                        result: planner.plan(from: start, goal: problem.goal, actions: fixed)
                            .map { .success($0) } ?? .failure(.unreachable),
                        statistics: GOAPSearchStatistics(
                            expandedNodes: 0, generatedNodes: 0, reachedStates: 0, reopenedNodes: 0, peakFrontier: 0
                        ),
                        closest: GOAPPlan(actions: [], states: [start]),
                        remainingDistance: 0,
                        inapplicableActions: []
                    )
                }

                switch report.result {
                case .success: endings.insert("plan")
                case .failure(.unreachable): endings.insert("unreachable")
                case .failure(.nodeLimitReached), .failure(.timeLimitReached), .failure(.cancelled):
                    endings.insert("gave up")
                }
                mostMade = max(mostMade, states.made)

                // The search is over and the table gone: what is alive is what
                // the report holds, the start, and the fixed list. An optimized
                // build lets go of a value after its last use, so the three are
                // held on to while they are counted.
                withExtendedLifetime((start, fixed, report)) {
                    let held = Set(report.closest.states.map { ObjectIdentifier($0.token) })
                        .union(report.plan?.states.map { ObjectIdentifier($0.token) } ?? [])
                        .union([ObjectIdentifier(start.token)])
                    XCTAssertEqual(states.alive, held.count, "problem \(index): states outliving the search")
                    let heldActions = Set(report.closest.actions.map { ObjectIdentifier($0.token) })
                        .union(report.plan?.actions.map { ObjectIdentifier($0.token) } ?? [])
                        .union(fixed.map { ObjectIdentifier($0.token) })
                    XCTAssertEqual(lists.alive, heldActions.count, "problem \(index): actions outliving the search")
                }
            }

            XCTAssertEqual(states.alive, 0, "problem \(index): states never let go of")
            XCTAssertEqual(lists.alive, 0, "problem \(index): actions never let go of")
        }

        XCTAssertEqual(endings, ["plan", "unreachable", "gave up"])
        // Enough states in one search for the table to have grown many times.
        XCTAssertGreaterThan(mostMade, 2_000)
    }

    // MARK: - The hashes the built-in states give

    func testEqualBooleanStatesHaveTheSameSearchHashAndNearbyOnesDoNot() {
        var generator = Generator(state: 0xB001_EA4)
        for _ in 0..<500 {
            let bits = UInt64.random(in: .min ... .max, using: &generator)
            let mask = UInt64.random(in: .min ... .max, using: &generator)
            let state = BooleanWorldState(bits: bits, mask: mask)

            // The same state, come by another way.
            var built = BooleanWorldState()
            for fact in 0..<64 {
                if let value = state.get(fact) { built.set(fact, to: value) }
            }
            XCTAssertEqual(built, state)
            XCTAssertEqual(built.searchHash, state.searchHash)

            // One fact different, in any of the three ways a fact can be.
            for fact in 0..<64 {
                var other = state
                switch state.get(fact) {
                case nil: other.set(fact, to: Bool.random(using: &generator))
                case let value?: if Bool.random(using: &generator) { other.set(fact, to: !value) } else { other.clear(fact) }
                }
                XCTAssertNotEqual(other.searchHash, state.searchHash, "fact \(fact)")
                XCTAssertNotEqual(
                    GOAPSearchTable<BooleanWorldState>.tag(of: other), GOAPSearchTable<BooleanWorldState>.tag(of: state),
                    "fact \(fact): 32 bits of 64, and a difference this plain should reach them"
                )
            }
        }
    }

    func testEqualRichStatesHaveTheSameSearchHashAndNearbyOnesDoNot() {
        var generator = Generator(state: 0x41C4_EA4)
        var compared = 0
        for _ in 0..<300 {
            let problem = MixedProblem.random(&generator).library
            // States a search would meet: the start, and one step on.
            var states = [problem.start]
            for action in problem.actions where problem.start.satisfies(action.preconditions) {
                states.append(problem.start.applying(action.effects))
            }
            for state in states {
                // The same facts written down afresh.
                let again = RichWorldState<MixedFact>(state.values)
                XCTAssertEqual(again, state)
                XCTAssertEqual(again.searchHash, state.searchHash)
            }
            for one in states.indices {
                for other in states.indices where other > one {
                    if states[one] == states[other] {
                        XCTAssertEqual(states[one].searchHash, states[other].searchHash)
                    } else {
                        XCTAssertNotEqual(states[one].searchHash, states[other].searchHash)
                        compared += 1
                    }
                }
            }
        }
        XCTAssertGreaterThan(compared, 300)
    }

    /// How far, on average and at worst, a state ends up from the slot its
    /// hash names when `states` are put into a table with twice as many
    /// slots as there are states, rounded up to a power of two — the table
    /// at its fullest.
    private func displacement<State: WorldState>(of states: [State]) -> (mean: Double, worst: Int) {
        var bits: UInt64 = 5
        while (1 << bits) < states.count * 2 { bits += 1 }
        let mask = (1 << Int(bits)) - 1
        var taken = [Bool](repeating: false, count: mask + 1)
        var total = 0
        var worst = 0
        for state in states {
            var position = Int(GOAPSearchTable<State>.tag(of: state) >> (32 - bits))
            var steps = 0
            while taken[position] {
                position = (position + 1) & mask
                steps += 1
            }
            taken[position] = true
            total += steps
            worst = max(worst, steps)
        }
        return (Double(total) / Double(states.count), worst)
    }

    /// The table does not take a hash as it comes: it multiplies it out, so
    /// that one which varies only at one end of the word, or counts up by
    /// ones, still fills the slots evenly.
    func testTheTableSpreadsAHashThatIsNotSpread() {
        let counted: [BooleanWorldState] = (0..<4096 as Range<UInt64>).map { BooleanWorldState(bits: $0, mask: 0xFFFF) }

        // The words as they are: a counter in the low bits.
        var (mean, worst) = displacement(of: counted.map { Rehashed<Unmixed>(inner: $0) })
        XCTAssertLessThan(mean, 1.5, "a hash that counts up: mean")
        XCTAssertLessThan(worst, 48, "a hash that counts up: worst")

        // The same counter, in the high bits only.
        (mean, worst) = displacement(of: counted.map { Rehashed<HighHalfOnly>(inner: $0) })
        XCTAssertLessThan(mean, 1.5, "a hash that varies only in its high half: mean")
        XCTAssertLessThan(worst, 48, "a hash that varies only in its high half: worst")

        // A good hash of 32 bits, sign-extended to 64.
        (mean, worst) = displacement(of: counted.map { Rehashed<ThirtyTwoBits>(inner: $0) })
        XCTAssertLessThan(mean, 1.5, "a hash of 32 bits: mean")
        XCTAssertLessThan(worst, 48, "a hash of 32 bits: worst")

        // And all of them tell every state from every other by the 32 bits kept.
        XCTAssertEqual(Set(counted.map { GOAPSearchTable<Rehashed<Unmixed>>.tag(of: Rehashed(inner: $0)) }).count, 4096)
        XCTAssertEqual(Set(counted.map { GOAPSearchTable<Rehashed<HighHalfOnly>>.tag(of: Rehashed(inner: $0)) }).count, 4096)
    }

    /// Families of states a search really meets: a few facts changing while
    /// the rest stand still, wherever in the word those few are.
    func testTheBuiltInHashesSpreadStatesOverTheTable() {
        var generator = Generator(state: 0x5B4EAD)
        var families: [(name: String, states: [BooleanWorldState])] = []

        for shift in [0, 13, 29, 40, 52] as [UInt64] {
            families.append((
                "every setting of 12 facts from the \(shift)th",
                (0..<4096 as Range<UInt64>).map { BooleanWorldState(bits: $0 << shift, mask: 0xFFF << shift) }
            ))
        }
        families.append((
            "every setting of 12 facts, six at each end of the word",
            (0..<4096 as Range<UInt64>).map { BooleanWorldState(bits: ($0 & 63) | (($0 >> 6) << 58), mask: 63 | (63 << 58)) }
        ))
        families.append((
            "every setting of 12 facts among 40 that stand still",
            (0..<4096 as Range<UInt64>).map {
                BooleanWorldState(bits: 0x5A5A_5A00 | ($0 & 0xFF) | (($0 >> 8) << 36), mask: (1 << 40) - 1)
            }
        ))
        families.append((
            "facts becoming known one after another",
            (0..<4096 as Range<UInt64>).map { BooleanWorldState(bits: $0 & 0x555, mask: $0) }
        ))
        // The two constants the hash sets its words off by. A product is zero
        // when a factor is, so these are the states a multiplication alone
        // would hash alike: every setting of twelve facts under a mask that
        // is the one constant, and twelve facts becoming known while the
        // facts that are true spell the other.
        func deposited(_ number: UInt64, into places: UInt64) -> UInt64 {
            var result: UInt64 = 0
            var left = places
            var bit: UInt64 = 1
            while left != 0 && bit < 4096 {
                let lowest = left & (0 &- left)
                if number & bit != 0 { result |= lowest }
                left &= left &- 1
                bit <<= 1
            }
            return result
        }
        let maskConstant: UInt64 = 0x1656_67B1_9E37_79F9
        let bitsConstant: UInt64 = 0xC2B2_AE3D_27D4_EB4F
        families.append((
            "every setting of 12 facts under the mask the hash sets off by",
            (0..<4096 as Range<UInt64>).map { BooleanWorldState(bits: deposited($0, into: maskConstant), mask: maskConstant) }
        ))
        families.append((
            "12 facts becoming known beside the true facts the hash sets off by",
            (0..<4096 as Range<UInt64>).map {
                BooleanWorldState(bits: bitsConstant, mask: bitsConstant | deposited($0, into: ~bitsConstant))
            }
        ))
        families.append((
            "states drawn at random",
            (0..<4096).map { _ in
                let mask = UInt64.random(in: .min ... .max, using: &generator)
                return BooleanWorldState(bits: UInt64.random(in: .min ... .max, using: &generator), mask: mask)
            }
        ))

        // A hash as good as chance gives a mean a little under one half at
        // this load, and a worst case in the teens for some thousands of
        // states. A hash that folds a family onto a few slots gives hundreds.
        for family in families {
            XCTAssertEqual(Set(family.states).count, family.states.count, family.name)
            let (mean, worst) = displacement(of: family.states)
            XCTAssertLessThan(mean, 1.5, "\(family.name): mean")
            XCTAssertLessThan(worst, 48, "\(family.name): worst")
        }

        // The same for states with numbers and text in them.
        typealias Rich = RichWorldState<MixedFact>
        func fact(_ number: Int) -> MixedFact { MixedFact(rawValue: number) }
        func family(_ make: (Int) -> [MixedFact: StateValue]) -> [Rich] {
            (0..<4096).map { Rich(make($0)) }
        }
        func flag(_ setting: Int, _ bit: Int) -> StateValue { .bool((setting >> bit) & 1 != 0) }

        var rich: [(name: String, states: [Rich])] = []
        rich.append(("a number counting up", family { [fact(10): .integer($0), fact(0): .bool(true)] }))
        rich.append(("two numbers", family { [fact(10): .integer($0 % 64), fact(131): .integer($0 / 64)] }))
        rich.append(("a number and flags", family { setting in
            let quarter: Double = Double(setting / 16) / 4
            return [
                fact(12): .real(quarter), fact(1): flag(setting, 0), fact(63): flag(setting, 1),
                fact(84): flag(setting, 2), fact(189): flag(setting, 3),
            ]
        }))
        rich.append(("flags alone, beyond the first word", family { setting in
            var facts: [MixedFact: StateValue] = [:]
            // Twelve yes-or-no facts from one end of the schema to the other.
            for (bit, number) in [0, 21, 42, 63, 84, 105, 126, 147, 168, 189, 5, 66].enumerated() {
                facts[fact(number)] = flag(setting, bit)
            }
            return facts
        }))
        rich.append(("text", family { [fact(17): .text("room \($0)"), fact(10): .integer(3)] }))
        for family in rich {
            XCTAssertEqual(Set(family.states).count, family.states.count, family.name)
            let (mean, worst) = displacement(of: family.states)
            XCTAssertLessThan(mean, 1.5, "\(family.name): mean")
            XCTAssertLessThan(worst, 48, "\(family.name): worst")
        }
    }
}
