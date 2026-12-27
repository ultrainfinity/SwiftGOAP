import XCTest
@testable import SwiftGOAP

/// Before `plan` searches over a fixed list of actions, it asks the start
/// state what its facts could come to hold, and does not search for a goal
/// that cannot hold even of that. Choosing among goals does the same, and so
/// does an agent, through `searchUnlessRuledOut`. `search` always searches.
///
/// The one thing that must never happen is a goal with a plan being turned
/// away. So the first tests here walk every state the actions really reach
/// and require each of them, and every precondition met along the way, to be
/// within what `reachability(with:)` allows. The rest is what the planner
/// makes of the answer.
final class ReachabilityTests: XCTestCase {
    typealias Generator = PropertyBasedTests.SplitMix64
    typealias Flat = BasicAction<BooleanWorldState>

    /// Every state `actions` reach from `start`, up to `limit` of them, and
    /// whether that is all of them.
    private func reachable<Action: GOAPAction>(
        from start: Action.State, by actions: [Action], limit: Int
    ) -> (states: [Action.State], complete: Bool) {
        var seen: Set<Action.State> = [start]
        var order = [start]
        var next = 0
        while next < order.count {
            let state = order[next]
            next += 1
            for action in actions where state.satisfies(action.preconditions) {
                let reached = state.applying(action.effects)
                if seen.insert(reached).inserted {
                    if order.count == limit { return (order, false) }
                    order.append(reached)
                }
            }
        }
        return (order, true)
    }

    // MARK: - Nothing reachable is ruled out

    func testEveryStateTheActionsReachIsWithinWhatBooleanReachabilityAllows() {
        let fuzz = Fuzz(self, seed: 0x4EAC_4AB1E, cases: 500)
        var generator = fuzz.generator
        var ruledOut = 0
        var planned = 0
        var searchedInVain = 0

        for index in 0..<fuzz.cases {
            fuzz.begin(index)
            var problem = SearchTableTests.booleanProblem(index, &generator)
            // Every other problem starts with some of its facts unknown.
            if index % 2 == 1 {
                for fact in 0..<64 where problem.start.get(fact) != nil && Int.random(in: 0..<3, using: &generator) == 0 {
                    problem.start.clear(fact)
                }
            }
            let actions = problem.steps.map {
                Flat(name: $0.name, cost: $0.cost, preconditions: $0.needs, effects: $0.gives)
            }
            guard let reachability = problem.start.reachability(with: actions) else {
                return XCTFail("BooleanWorldState works its reachability out")
            }
            // The problems that lose facts have ten at most, each true, false
            // or unknown; the others have twelve at most, all known.
            let (states, complete) = reachable(from: problem.start, by: actions, limit: 59_049)
            XCTAssertTrue(complete, "problem \(index)")

            // A state is its own conditions: every fact it knows, as it is.
            var goalHoldsSomewhere = false
            for state in states {
                XCTAssertTrue(BooleanWorldState.mayHold(state, in: reachability), "problem \(index): a reached state")
                for action in actions where state.satisfies(action.preconditions) {
                    XCTAssertTrue(
                        BooleanWorldState.mayHold(action.preconditions, in: reachability),
                        "problem \(index): \(action.name) applies somewhere"
                    )
                }
                if state.satisfies(problem.goal) { goalHoldsSomewhere = true }
            }
            let mayHold = BooleanWorldState.mayHold(problem.goal, in: reachability)
            if goalHoldsSomewhere {
                XCTAssertTrue(mayHold, "problem \(index): a goal that is reached was ruled out")
                planned += 1
            } else if mayHold {
                searchedInVain += 1
            } else {
                ruledOut += 1
            }

            // And with the check the planner finds what a search finds.
            let planner = GOAPPlanner<BooleanWorldState>(maxNodes: 20_000)
            let unchecked = planner.search(from: problem.start, goal: problem.goal, actions: actions)
            let checked = planner.searchUnlessRuledOut(from: problem.start, goal: problem.goal, actions: actions)
            let plan = planner.plan(from: problem.start, goal: problem.goal, actions: actions)
            XCTAssertEqual(plan?.actions.map(\.name), unchecked.plan?.actions.map(\.name), "problem \(index)")
            XCTAssertEqual(plan?.states, unchecked.plan?.states, "problem \(index)")
            XCTAssertEqual(checked.failure, unchecked.failure, "problem \(index)")
            XCTAssertEqual(checked.plan?.actions.map(\.name), unchecked.plan?.actions.map(\.name), "problem \(index)")
            XCTAssertEqual(checked.plan?.states, unchecked.plan?.states, "problem \(index)")
            if mayHold || problem.start.satisfies(problem.goal) {
                XCTAssertEqual(checked.statistics, unchecked.statistics, "problem \(index)")
                XCTAssertEqual(checked.closest.states, unchecked.closest.states, "problem \(index)")
                XCTAssertEqual(checked.inapplicableActions, unchecked.inapplicableActions, "problem \(index)")
            } else {
                XCTAssertEqual(checked.statistics.expandedNodes, 0, "problem \(index)")
                // What is listed as never applying, never applied.
                XCTAssertTrue(
                    Set(checked.inapplicableActions).isSubset(of: Set(unchecked.inapplicableActions)), "problem \(index)"
                )
            }
        }
        fuzz.finish()
        if fuzz.isStandard {
            // All three kinds, in numbers: goals with a plan, goals ruled out
            // beforehand, and goals out of reach that only a search shows to be.
            XCTAssertGreaterThan(planned, 100)
            XCTAssertGreaterThan(ruledOut, 60)
            XCTAssertGreaterThan(searchedInVain, 8)
        }
    }

    func testEveryStateTheActionsReachIsWithinWhatRichReachabilityAllows() {
        typealias Rich = RichWorldState<MixedFact>
        let fuzz = Fuzz(self, seed: 0x41C4_4EAC4, cases: 400)
        var generator = fuzz.generator
        var ruledOut = 0
        var planned = 0
        var statesSeen = 0
        var preconditionsMet = 0

        for index in 0..<fuzz.cases {
            fuzz.begin(index)
            let problem = MixedProblem.random(&generator).library
            guard let reachability = problem.start.reachability(with: problem.actions) else {
                return XCTFail("RichWorldState works its reachability out")
            }
            // Numbers can grow without end, so the walk is cut off; what it
            // reaches before that is reached all the same.
            let (states, _) = reachable(from: problem.start, by: problem.actions, limit: 400)
            statesSeen += states.count

            var goalHoldsSomewhere = false
            for state in states {
                // The state as conditions: every fact it knows, equal to what it is.
                let exactly = RichConditions<MixedFact>(state.values.mapValues { StateCondition.equals($0) })
                // A value that is not a number equals nothing, itself included.
                if state.satisfies(exactly) {
                    XCTAssertTrue(Rich.mayHold(exactly, in: reachability), "problem \(index): a reached state, \(state.values)")
                }
                for action in problem.actions where state.satisfies(action.preconditions) {
                    preconditionsMet += 1
                    XCTAssertTrue(
                        Rich.mayHold(action.preconditions, in: reachability),
                        "problem \(index): \(action.name) applies in \(state.values)"
                    )
                }
                if state.satisfies(problem.goal) { goalHoldsSomewhere = true }
            }
            let mayHold = Rich.mayHold(problem.goal, in: reachability)
            if goalHoldsSomewhere {
                XCTAssertTrue(mayHold, "problem \(index): a goal that is reached was ruled out")
                planned += 1
            } else if !mayHold {
                ruledOut += 1
            }

            let planner = GOAPPlanner<Rich>(maxNodes: 600)
            let unchecked = planner.search(from: problem.start, goal: problem.goal, actions: problem.actions)
            let checked = planner.searchUnlessRuledOut(from: problem.start, goal: problem.goal, actions: problem.actions)
            XCTAssertEqual(checked.plan?.actions.map(\.name), unchecked.plan?.actions.map(\.name), "problem \(index)")
            XCTAssertEqual(
                planner.plan(from: problem.start, goal: problem.goal, actions: problem.actions)?.actions.map(\.name),
                unchecked.plan?.actions.map(\.name), "problem \(index)"
            )
            if mayHold || problem.start.satisfies(problem.goal) {
                XCTAssertEqual(checked.failure, unchecked.failure, "problem \(index)")
                XCTAssertEqual(checked.statistics, unchecked.statistics, "problem \(index)")
            } else {
                // Ruled out: the search without the check found no plan
                // either, whether it ran out of states or of nodes.
                XCTAssertNil(unchecked.plan, "problem \(index)")
                XCTAssertEqual(checked.failure, .unreachable, "problem \(index)")
                XCTAssertEqual(checked.statistics.expandedNodes, 0, "problem \(index)")
            }
        }
        fuzz.finish()
        if fuzz.isStandard {
            XCTAssertGreaterThan(planned, 40)
            XCTAssertGreaterThan(ruledOut, 100)
            XCTAssertGreaterThan(statesSeen, 10_000)
            XCTAssertGreaterThan(preconditionsMet, 10_000)
        }
    }

    // MARK: - What a boolean fact could be

    func testAnActionsEffectsCountOnceItsPreconditionsCouldHoldInAnyOrderOfTheList() {
        // A chain, listed backwards: each action waits on the one after it.
        let chain = (0..<12).reversed().map { step in
            Flat(name: "step\(step)", preconditions: .facts([(step, true)]), effects: .facts([(step + 1, true)]))
        }
        let start = BooleanWorldState.facts([(0, true)])
        let reachability = start.reachability(with: chain)!
        XCTAssertTrue(BooleanWorldState.mayHold(.facts([(12, true)]), in: reachability))
        // Nothing ever makes a fact false here, and nothing touches the 14th.
        // The 13th starts unknown, which passes for false.
        XCTAssertFalse(BooleanWorldState.mayHold(.facts([(0, false)]), in: reachability))
        XCTAssertTrue(BooleanWorldState.mayHold(.facts([(12, false)]), in: reachability))
        XCTAssertFalse(BooleanWorldState.mayHold(.facts([(13, true)]), in: reachability))
        XCTAssertNotNil(GOAPPlanner<BooleanWorldState>().plan(from: start, goal: .facts([(12, true)]), actions: chain))
    }

    /// `BooleanWorldState.satisfies` compares bits and does not ask what the
    /// state knows: a fact that is unknown passes for false. So it has to
    /// here, or a goal that asks for it false would be turned away.
    func testAFactThatIsUnknownPassesForFalseAndCanBeTrueOnlyIfSet() {
        let start = BooleanWorldState.facts([(0, true)])
        XCTAssertTrue(start.satisfies(.facts([(1, false)])))
        let actions = [Flat(name: "flip", preconditions: .facts([(0, true)]), effects: .facts([(0, false)]))]
        let reachability = start.reachability(with: actions)!
        XCTAssertTrue(BooleanWorldState.mayHold(.facts([(0, true)]), in: reachability))
        XCTAssertTrue(BooleanWorldState.mayHold(.facts([(0, false)]), in: reachability))
        XCTAssertFalse(BooleanWorldState.mayHold(.facts([(1, true)]), in: reachability))
        XCTAssertTrue(BooleanWorldState.mayHold(.facts([(1, false)]), in: reachability))
        XCTAssertTrue(BooleanWorldState.mayHold(BooleanWorldState(), in: reachability), "no conditions hold of anything")
    }

    func testAGoalOrAPreconditionThatWantsAnUnknownFactFalseIsNotTurnedAway() {
        let start = BooleanWorldState.facts([(0, false)])
        let planner = GOAPPlanner<BooleanWorldState>()
        let searching = GOAPPlanner<BooleanWorldState>(checksReachability: false)

        // In the goal.
        let open = [Flat(name: "open", preconditions: BooleanWorldState(), effects: .facts([(0, true)]))]
        let goal = BooleanWorldState.facts([(0, true), (1, false)])
        XCTAssertEqual(searching.plan(from: start, goal: goal, actions: open)?.actions.map(\.name), ["open"])
        XCTAssertEqual(planner.plan(from: start, goal: goal, actions: open)?.actions.map(\.name), ["open"])

        // In a precondition.
        let careful = [Flat(name: "open", preconditions: .facts([(1, false)]), effects: .facts([(0, true)]))]
        XCTAssertEqual(planner.plan(from: start, goal: .facts([(0, true)]), actions: careful)?.actions.map(\.name), ["open"])
        var agent = GOAPAgent(
            goals: [GOAPGoal(name: "open", conditions: BooleanWorldState.facts([(0, true)]), priority: 1)], actions: careful
        )
        XCTAssertEqual(agent.update(observing: start).current?.name, "open")
    }

    func testFactsAreTakenOneByOneSoSomeGoalsOutOfReachAreNotRuledOut() {
        // Either fact can be made true, but each only by making the other false.
        let start = BooleanWorldState.facts([(0, false), (1, false)])
        let actions = [
            Flat(name: "left", preconditions: BooleanWorldState(), effects: .facts([(0, true), (1, false)])),
            Flat(name: "right", preconditions: BooleanWorldState(), effects: .facts([(0, false), (1, true)])),
        ]
        let both = BooleanWorldState.facts([(0, true), (1, true)])
        XCTAssertTrue(BooleanWorldState.mayHold(both, in: start.reachability(with: actions)!))

        // So the planner searches, and the search says no.
        let report = GOAPPlanner<BooleanWorldState>().searchUnlessRuledOut(from: start, goal: both, actions: actions)
        XCTAssertEqual(report.failure, .unreachable)
        XCTAssertEqual(report.statistics.expandedNodes, 3)
    }

    // MARK: - What a number or a text could be

    enum Ship: Int, RichFact {
        case docked, credits, fuel, port, cargo
        var kind: FactKind {
            switch self {
            case .docked: return .bool
            case .credits, .fuel, .cargo: return .number
            case .port: return .text
            }
        }
        static let schema = RichSchema<Ship>()
    }
    typealias ShipAction = BasicAction<RichWorldState<Ship>>

    private func mayHold(
        _ conditions: RichConditions<Ship>, from start: RichWorldState<Ship>, with actions: [ShipAction]
    ) -> Bool {
        RichWorldState<Ship>.mayHold(conditions, in: start.reachability(with: actions)!)
    }

    func testANumberCanOnlyGoTheWaySomeActionTakesIt() {
        let start: RichWorldState<Ship> = [.credits: 50, .fuel: 10]
        let spend = ShipAction(name: "spend", preconditions: [.credits: .atLeast(10)], effects: [.credits: .subtract(10)])
        let earn = ShipAction(name: "earn", preconditions: [.fuel: .atLeast(1)], effects: [.credits: .add(25), .fuel: .subtract(1)])

        // Spending alone never gets above 50.
        XCTAssertFalse(mayHold([.credits: .atLeast(60)], from: start, with: [spend]))
        XCTAssertFalse(mayHold([.credits: .greaterThan(50)], from: start, with: [spend]))
        XCTAssertTrue(mayHold([.credits: .atLeast(50)], from: start, with: [spend]))
        XCTAssertTrue(mayHold([.credits: .atMost(0)], from: start, with: [spend]))
        XCTAssertTrue(mayHold([.credits: .equals(20)], from: start, with: [spend]))
        XCTAssertFalse(mayHold([.credits: .equals(60)], from: start, with: [spend]))
        // Earning opens it upwards — without limit, though the fuel runs out.
        XCTAssertTrue(mayHold([.credits: .atLeast(1_000_000)], from: start, with: [spend, earn]))
        XCTAssertFalse(mayHold([.fuel: .atLeast(11)], from: start, with: [spend, earn]))
        XCTAssertTrue(mayHold([.fuel: .lessThan(0)], from: start, with: [spend, earn]), "more than the truth allows")
        // An amount of nothing moves nothing.
        let idle = ShipAction(name: "idle", preconditions: [:], effects: [.credits: .add(0)])
        XCTAssertFalse(mayHold([.credits: .notEquals(50)], from: start, with: [idle]))
        XCTAssertTrue(mayHold([.credits: .notEquals(50)], from: start, with: [spend]))
        XCTAssertTrue(mayHold([.credits: .notEquals(49)], from: start, with: [idle]))
    }

    func testANumberThatIsSetCouldBeAnythingBetweenTheValuesItIsSetTo() {
        let start: RichWorldState<Ship> = [.cargo: 2]
        let load = ShipAction(name: "load", preconditions: [:], effects: [.cargo: .set(8)])
        XCTAssertTrue(mayHold([.cargo: .equals(8)], from: start, with: [load]))
        XCTAssertTrue(mayHold([.cargo: .equals(5)], from: start, with: [load]), "more than the truth allows")
        XCTAssertFalse(mayHold([.cargo: .equals(9)], from: start, with: [load]))
        XCTAssertFalse(mayHold([.cargo: .lessThan(2)], from: start, with: [load]))
        XCTAssertTrue(mayHold([.cargo: .equals(.real(8))], from: start, with: [load]))
        XCTAssertFalse(mayHold([.cargo: .equals(.real(8.5))], from: start, with: [load]))
    }

    func testAnUnknownFactPassesNoTestUntilSomeActionCouldSetIt() {
        let start: RichWorldState<Ship> = [.docked: true]
        // Adding to a fact that is unknown is not something that can happen.
        let refuel = ShipAction(name: "refuel", preconditions: [.fuel: .atLeast(0)], effects: [.fuel: .add(5)])
        XCTAssertFalse(mayHold([.fuel: .atLeast(0)], from: start, with: [refuel]))
        XCTAssertFalse(mayHold([.fuel: .notEquals(3)], from: start, with: [refuel]))
        XCTAssertFalse(mayHold([.port: .notEquals("Ceres")], from: start, with: [refuel]))

        // Not even for an action that asks nothing: taken for real, it would
        // stop the program, so there is no state after it to allow for.
        let topUp = ShipAction(name: "top up", preconditions: [:], effects: [.fuel: .add(5), .docked: false])
        XCTAssertFalse(mayHold([.fuel: .atLeast(0)], from: start, with: [topUp]))
        XCTAssertTrue(mayHold([.docked: false], from: start, with: [topUp]))

        let fill = ShipAction(name: "fill", preconditions: [.docked: true], effects: [.fuel: .set(1)])
        XCTAssertTrue(mayHold([.fuel: .atLeast(100)], from: start, with: [refuel, fill]))
        XCTAssertTrue(mayHold([.fuel: .atLeast(100)], from: start, with: [fill, refuel]))
        XCTAssertFalse(mayHold([.fuel: .atLeast(100)], from: start, with: [fill]))
        // The dock is never left, so nothing needs it left.
        XCTAssertFalse(mayHold([.docked: false], from: start, with: [refuel, fill]))
    }

    /// An addition to a fact not yet known is left out — and has to be come
    /// back to when a later action in the list makes the fact known, even
    /// though no action was passed over on its preconditions.
    func testAnAdditionWaitsForTheActionFurtherDownThatMakesItsFactKnown() {
        let start: RichWorldState<Ship> = [.docked: true]
        // `add` needs the ship both docked and laden, which only `fill`
        // after `toggle` gives — and by then the credits are known.
        let actions = [
            ShipAction(name: "toggle", preconditions: [:], effects: [.docked: false, .cargo: .set(1)]),
            ShipAction(name: "add", preconditions: [.docked: true, .cargo: .atLeast(1)], effects: [.credits: .add(5)]),
            ShipAction(name: "fill", preconditions: [:], effects: [.credits: .set(1), .docked: true]),
        ]
        let goal: RichConditions<Ship> = [.credits: .atLeast(6)]
        XCTAssertTrue(mayHold(goal, from: start, with: actions))
        let found = GOAPPlanner<RichWorldState<Ship>>().plan(from: start, goal: goal, actions: actions)
        let searched = GOAPPlanner<RichWorldState<Ship>>(checksReachability: false).plan(from: start, goal: goal, actions: actions)
        XCTAssertEqual(searched?.actions.map(\.name), ["toggle", "fill", "add"])
        XCTAssertEqual(found?.actions.map(\.name), ["toggle", "fill", "add"])
        // In any order of the list.
        for order in [[2, 1, 0], [1, 0, 2], [1, 2, 0], [0, 2, 1], [2, 0, 1]] {
            XCTAssertTrue(mayHold(goal, from: start, with: order.map { actions[$0] }), "\(order)")
        }
    }

    /// Small domains over a few numbers, a flag and a text, many of them
    /// starting unknown, with every kind of condition and effect. The walk
    /// takes every step that can be taken — one that would add to an unknown
    /// fact cannot — and all it reaches has to be within the reachability.
    func testEveryStateOfSmallNumericDomainsIsWithinWhatReachabilityAllows() {
        typealias Rich = RichWorldState<Ship>
        let fuzz = Fuzz(self, seed: 0x5417_D0CC, cases: 1_500)
        var generator = fuzz.generator
        let numbers: [Ship] = [.credits, .fuel, .cargo]
        let ports = ["Ceres", "Vesta", "Pallas", "Hygiea", "Juno", "Eros"]

        func number() -> StateValue {
            switch Int.random(in: 0..<8, using: &generator) {
            case 0: return .real(Double(Int.random(in: -4...8, using: &generator)) / 2)
            case 1: return .integer(Int.max - Int.random(in: 0...2, using: &generator))
            default: return .integer(Int.random(in: -3...6, using: &generator))
            }
        }
        func condition() -> (Ship, StateCondition) {
            switch Int.random(in: 0..<6, using: &generator) {
            case 0: return (.docked, .equals(.bool(Bool.random(using: &generator))))
            case 1:
                let port = StateValue.text(ports.randomElement(using: &generator)!)
                return (.port, Bool.random(using: &generator) ? .equals(port) : .notEquals(port))
            default:
                let fact = numbers.randomElement(using: &generator)!
                let threshold = Double(Int.random(in: -4...10, using: &generator)) / 2
                switch Int.random(in: 0..<6, using: &generator) {
                case 0: return (fact, .equals(number()))
                case 1: return (fact, .notEquals(number()))
                case 2: return (fact, .greaterThan(threshold))
                case 3: return (fact, .atLeast(threshold))
                case 4: return (fact, .lessThan(threshold))
                default: return (fact, .atMost(threshold))
                }
            }
        }
        func effect() -> (Ship, StateEffect) {
            switch Int.random(in: 0..<7, using: &generator) {
            case 0: return (.docked, .set(.bool(Bool.random(using: &generator))))
            case 1: return (.port, .set(.text(ports.randomElement(using: &generator)!)))
            default:
                let fact = numbers.randomElement(using: &generator)!
                let amount = [0, 1, 2, 0.5, 3][Int.random(in: 0..<5, using: &generator)]
                switch Int.random(in: 0..<4, using: &generator) {
                case 0: return (fact, .set(number()))
                case 1: return (fact, .subtract(amount))
                default: return (fact, .add(amount))
                }
            }
        }

        var statesSeen = 0
        var checks = 0
        var ruledOut = 0
        var addsToUnknownSkipped = 0
        for index in 0..<fuzz.cases {
            fuzz.begin(index)
            var start: [Ship: StateValue] = [:]
            if Bool.random(using: &generator) { start[.docked] = .bool(Bool.random(using: &generator)) }
            if Bool.random(using: &generator) { start[.port] = .text(ports.randomElement(using: &generator)!) }
            for fact in numbers where Bool.random(using: &generator) { start[fact] = number() }

            var needs: [[Ship: StateCondition]] = []
            var gives: [[Ship: StateEffect]] = []
            for _ in 0..<Int.random(in: 2...6, using: &generator) {
                var need: [Ship: StateCondition] = [:]
                for _ in 0..<Int.random(in: 0...2, using: &generator) { let (fact, test) = condition(); need[fact] = test }
                var give: [Ship: StateEffect] = [:]
                for _ in 0..<Int.random(in: 1...2, using: &generator) { let (fact, change) = effect(); give[fact] = change }
                needs.append(need)
                gives.append(give)
            }
            let actions = needs.indices.map {
                ShipAction(name: "a\($0)", preconditions: RichConditions(needs[$0]), effects: RichEffects(gives[$0]))
            }
            let first = Rich(start)
            let reachability = first.reachability(with: actions)!

            // Some conditions to ask about, beside the actions' own.
            var asked = needs.map { RichConditions<Ship>($0) }
            for _ in 0..<6 { let (fact, test) = condition(); asked.append([fact: test]) }

            var seen: Set<Rich> = [first]
            var order = [first]
            var next = 0
            while next < order.count && order.count < 120 {
                let state = order[next]
                next += 1
                for conditions in asked where state.satisfies(conditions) {
                    checks += 1
                    XCTAssertTrue(Rich.mayHold(conditions, in: reachability), "problem \(index): \(conditions.conditions) holds in \(state.values)")
                }
                let exactly = RichConditions<Ship>(state.values.mapValues { StateCondition.equals($0) })
                if state.satisfies(exactly) {
                    XCTAssertTrue(Rich.mayHold(exactly, in: reachability), "problem \(index): \(state.values) is reached")
                }
                for (place, action) in actions.enumerated() where state.satisfies(action.preconditions) {
                    // Adding to a fact that is unknown stops the program: not a step.
                    let addsToUnknown = gives[place].contains { fact, change in
                        if case .set = change { return false }
                        return state.values[fact] == nil
                    }
                    if addsToUnknown {
                        addsToUnknownSkipped += 1
                        continue
                    }
                    let reached = state.applying(action.effects)
                    if seen.insert(reached).inserted { order.append(reached) }
                }
            }
            statesSeen += order.count
            if asked.contains(where: { !Rich.mayHold($0, in: reachability) }) { ruledOut += 1 }
        }
        fuzz.finish()
        if fuzz.isStandard {
            XCTAssertGreaterThan(statesSeen, 30_000)
            XCTAssertGreaterThan(checks, 50_000)
            // The check has to be worth something on these too, and the walk has
            // to meet the additions that cannot be made.
            XCTAssertGreaterThan(ruledOut, 300)
            XCTAssertGreaterThan(addsToUnknownSkipped, 300)
        }
    }

    /// Two strings can share a fingerprint. A fact with one value is then
    /// told from the other string by the strings themselves.
    func testTwoStringsOfOneFingerprintAreStillTwoValues() {
        let start: RichWorldState<Ship> = [.port: "Ceres"]
        var reachability = start.reachability(with: [ShipAction]())!
        let ceres = StateValue.fingerprint("Ceres")
        XCTAssertFalse(reachability.textMayPass(ceres, "Ceres", text: 0, wanted: false))
        XCTAssertTrue(reachability.textMayPass(ceres, "Ceres", text: 0, wanted: true))
        // Another string that hashes as "Ceres" does: the port is not that string.
        XCTAssertTrue(reachability.textMayPass(ceres, "Seres", text: 0, wanted: false))

        // The same value again is no second value; a string that only hashes alike is.
        reachability.allow(fingerprint: ceres, "Ceres", text: 0)
        XCTAssertFalse(reachability.textMayPass(ceres, "Ceres", text: 0, wanted: false))
        reachability.allow(fingerprint: ceres, "Seres", text: 0)
        XCTAssertTrue(reachability.textMayPass(ceres, "Ceres", text: 0, wanted: false))
        XCTAssertTrue(reachability.textMayPass(ceres, "Seres", text: 0, wanted: false))
    }

    func testATextCouldBeAnyOfAFewValuesAndWithMoreThanFourAnything() {
        let start: RichWorldState<Ship> = [.port: "Ceres"]
        func jump(to port: String) -> ShipAction {
            ShipAction(name: "jump to \(port)", preconditions: [:], effects: [.port: .set(.text(port))])
        }
        XCTAssertTrue(mayHold([.port: "Ceres"], from: start, with: []))
        XCTAssertFalse(mayHold([.port: "Vesta"], from: start, with: []))
        XCTAssertFalse(mayHold([.port: .notEquals("Ceres")], from: start, with: []))
        XCTAssertTrue(mayHold([.port: .notEquals("Vesta")], from: start, with: []))

        let three = ["Vesta", "Pallas", "Hygiea"].map(jump)
        XCTAssertTrue(mayHold([.port: "Pallas"], from: start, with: three))
        XCTAssertTrue(mayHold([.port: .notEquals("Ceres")], from: start, with: three))
        XCTAssertFalse(mayHold([.port: "Earth"], from: start, with: three))

        // A fifth value, and the ship could be anywhere for all this knows.
        let four = three + [jump(to: "Juno")]
        XCTAssertTrue(mayHold([.port: "Earth"], from: start, with: four), "more than the truth allows")
        // The same value again is not another value.
        XCTAssertFalse(mayHold([.port: "Earth"], from: start, with: three + three))
    }

    func testNumbersAtTheEdgesAreNeverRuledOutWrongly() {
        let huge = Int.max - 1
        let start: RichWorldState<Ship> = [.credits: .integer(huge), .fuel: .real(.nan), .cargo: .real(.infinity)]
        XCTAssertTrue(mayHold([.credits: .equals(.integer(huge))], from: start, with: []))
        XCTAssertTrue(mayHold([.credits: .atLeast(Double(huge))], from: start, with: []))
        XCTAssertFalse(mayHold([.credits: .atMost(0)], from: start, with: []))
        // An integer this large is not exact as a `Double`, so its neighbour
        // cannot be told from it, and is let through.
        XCTAssertTrue(mayHold([.credits: .notEquals(.integer(huge))], from: start, with: []), "more than the truth allows")

        // Something that is not a number passes `notEquals` and nothing else;
        // here it is simply let through everything.
        XCTAssertTrue(start.satisfies([.fuel: .notEquals(1)]))
        XCTAssertTrue(mayHold([.fuel: .notEquals(1)], from: start, with: []))
        XCTAssertTrue(mayHold([.fuel: .atLeast(1)], from: start, with: []), "more than the truth allows")

        // Infinity less infinity is not a number.
        let drain = ShipAction(name: "drain", preconditions: [:], effects: [.cargo: .subtract(.infinity)])
        let after = start.applying(drain.effects)
        XCTAssertTrue(after.satisfies([.cargo: .notEquals(0)]))
        XCTAssertTrue(mayHold([.cargo: .notEquals(0)], from: start, with: [drain]))
        XCTAssertTrue(mayHold([.cargo: .equals(.real(.infinity))], from: start, with: []))
        XCTAssertFalse(mayHold([.cargo: .atMost(0)], from: start, with: []))
    }

    func testFactsBeyondTheFirstWordAreKeptTrackOfToo() {
        typealias Rich = RichWorldState<MixedFact>
        // By number: 0–9 of every twenty are yes-or-no, 10–16 numbers, 17–19 text.
        func fact(_ number: Int) -> MixedFact { MixedFact(rawValue: number) }
        let start = Rich([fact(141): .bool(false), fact(170): .integer(3), fact(179): .text("north")])
        let actions = [
            BasicAction<Rich>(name: "open", preconditions: [fact(141): false], effects: [fact(141): true, fact(185): true]),
            BasicAction<Rich>(name: "count", preconditions: [fact(185): true], effects: [fact(170): .add(1)]),
            BasicAction<Rich>(name: "turn", preconditions: [fact(170): .atLeast(4)], effects: [fact(179): .set("south")]),
        ]
        let reachability = start.reachability(with: actions)!
        XCTAssertTrue(Rich.mayHold([fact(141): true, fact(185): true], in: reachability))
        XCTAssertFalse(Rich.mayHold([fact(185): false], in: reachability))
        XCTAssertFalse(Rich.mayHold([fact(186): true], in: reachability))
        XCTAssertTrue(Rich.mayHold([fact(170): .atLeast(40)], in: reachability))
        XCTAssertFalse(Rich.mayHold([fact(170): .atMost(2)], in: reachability))
        XCTAssertTrue(Rich.mayHold([fact(179): "south"], in: reachability))
        XCTAssertFalse(Rich.mayHold([fact(179): "east"], in: reachability))
        XCTAssertFalse(Rich.mayHold([fact(150): .atLeast(0)], in: reachability))
    }

    // MARK: - What the planner makes of it

    // Facts: 0 has a key, 1 door open, 2 treasure, 3 a wing nothing leads to.
    private let room = BooleanWorldState.facts([(0, false), (1, false), (2, false), (3, false)])
    private var roomActions: [Flat] {
        [
            Flat(name: "find key", preconditions: .facts([(0, false)]), effects: .facts([(0, true)])),
            Flat(name: "open door", preconditions: .facts([(0, true)]), effects: .facts([(1, true)])),
            Flat(name: "cross the wing", preconditions: .facts([(3, true)]), effects: .facts([(2, true)])),
            Flat(name: "admire", preconditions: .facts([(2, true)]), effects: .facts([(1, true)])),
        ]
    }

    /// An action that counts how often its preconditions are read, which is
    /// once for every time some state, or the check beforehand, weighs it.
    struct Counted: GOAPAction {
        final class Tally: @unchecked Sendable {
            var reads = 0
        }

        typealias State = BooleanWorldState

        let base: Flat
        let tally: Tally

        var name: String { base.name }
        var cost: Int { base.cost }
        var preconditions: BooleanWorldState {
            tally.reads += 1
            return base.preconditions
        }
        var effects: BooleanWorldState { base.effects }
    }

    /// How often `body` has the preconditions of `roomActions` read.
    private func reads(_ body: ([Counted]) -> Void) -> Int {
        let tally = Counted.Tally()
        body(roomActions.map { Counted(base: $0, tally: tally) })
        return tally.reads
    }

    func testPlanDoesNotSearchForAGoalTheFactsRuleOut() {
        let treasure = BooleanWorldState.facts([(2, true)])
        let planner = GOAPPlanner<BooleanWorldState>()
        XCTAssertTrue(planner.checksReachability)
        XCTAssertNil(planner.plan(from: room, goal: treasure, actions: roomActions))

        // The check goes through the four actions twice: once, and once more
        // to see that the two passed over still cannot apply.
        XCTAssertEqual(reads { _ = planner.plan(from: room, goal: treasure, actions: $0) }, 8)
        // The search weighs all four in each of the three states it reaches.
        let searching = GOAPPlanner<BooleanWorldState>(checksReachability: false)
        XCTAssertNil(searching.plan(from: room, goal: treasure, actions: roomActions))
        XCTAssertEqual(reads { _ = searching.plan(from: room, goal: treasure, actions: $0) }, 12)

        var changed = planner
        changed.checksReachability = false
        XCTAssertEqual(reads { _ = changed.plan(from: room, goal: treasure, actions: $0) }, 12)
    }

    func testSearchAlwaysSearchesAndSaysHowFarTheActionsGet() {
        let both = BooleanWorldState.facts([(1, true), (2, true)])
        for planner in [GOAPPlanner<BooleanWorldState>(), GOAPPlanner<BooleanWorldState>(checksReachability: false)] {
            let report = planner.search(from: room, goal: both, actions: roomActions)
            XCTAssertEqual(report.failure, .unreachable)
            XCTAssertEqual(report.statistics.expandedNodes, 3)
            XCTAssertEqual(report.closest.actions.map(\.name), ["find key", "open door"])
            XCTAssertEqual(report.remainingDistance, 1)
            XCTAssertEqual(report.inapplicableActions, ["cross the wing", "admire"])
        }
    }

    func testTheReportOfAGoalRuledOutIsMadeWithoutASearch() {
        let treasure = BooleanWorldState.facts([(2, true)])
        let planner = GOAPPlanner<BooleanWorldState>()
        let report = planner.searchUnlessRuledOut(from: room, goal: treasure, actions: roomActions)
        XCTAssertEqual(report.failure, .unreachable)
        XCTAssertEqual(report.statistics, GOAPSearchStatistics(
            expandedNodes: 0, generatedNodes: 0, reachedStates: 1, reopenedNodes: 0, peakFrontier: 0
        ))
        // No search, so no state nearer the goal than the start.
        XCTAssertTrue(report.closest.isEmpty)
        XCTAssertEqual(report.closest.states, [room])
        XCTAssertEqual(report.remainingDistance, 1)
        // The actions that can apply nowhere, in the order given.
        XCTAssertEqual(report.inapplicableActions, ["cross the wing", "admire"])

        // With the check off it is the report of a search.
        let searched = GOAPPlanner<BooleanWorldState>(checksReachability: false)
            .searchUnlessRuledOut(from: room, goal: treasure, actions: roomActions)
        XCTAssertEqual(searched.failure, .unreachable)
        XCTAssertEqual(searched.statistics.expandedNodes, 3)
        XCTAssertEqual(searched.closest.actions.map(\.name), [])
        XCTAssertEqual(searched.inapplicableActions, ["cross the wing", "admire"])
    }

    func testAGoalThatHoldsOrHasAPlanIsUntouched() {
        let open = BooleanWorldState.facts([(1, true)])
        let planner = GOAPPlanner<BooleanWorldState>()
        let checked = planner.searchUnlessRuledOut(from: room, goal: open, actions: roomActions)
        let unchecked = planner.search(from: room, goal: open, actions: roomActions)
        XCTAssertEqual(checked.plan?.actions.map(\.name), ["find key", "open door"])
        XCTAssertEqual(checked.statistics, unchecked.statistics)
        XCTAssertEqual(checked.inapplicableActions, unchecked.inapplicableActions)
        XCTAssertEqual(planner.plan(from: room, goal: open, actions: roomActions)?.actions.map(\.name), ["find key", "open door"])

        // A goal that holds already is an empty plan, whatever the actions.
        XCTAssertEqual(planner.plan(from: room, goal: .facts([(3, false)]), actions: [Flat]())?.isEmpty, true)
        XCTAssertEqual(
            planner.searchUnlessRuledOut(from: room, goal: .facts([(3, false)]), actions: [Flat]()).plan?.isEmpty, true
        )
    }

    func testActionsFromAClosureAreNotGoneThroughBeforehand() {
        let treasure = BooleanWorldState.facts([(2, true)])
        let planner = GOAPPlanner<BooleanWorldState>()
        XCTAssertEqual(reads { actions in _ = planner.plan(from: room, goal: treasure, actionsFor: { _ in actions }) }, 12)
    }

    func testOneNameIsListedOnceAndNotAtAllIfAnyActionOfItCouldApply() {
        let actions = roomActions + [
            Flat(name: "admire", preconditions: .facts([(1, true)]), effects: .facts([(1, true)])),
            Flat(name: "cross the wing", preconditions: .facts([(3, true), (0, true)]), effects: .facts([(2, true)])),
        ]
        let report = GOAPPlanner<BooleanWorldState>()
            .searchUnlessRuledOut(from: room, goal: .facts([(2, true)]), actions: actions)
        XCTAssertEqual(report.statistics.expandedNodes, 0)
        XCTAssertEqual(report.inapplicableActions, ["cross the wing"])
    }

    func testChoosingAGoalPassesOverTheOnesRuledOut() {
        let goals = [
            GOAPGoal<BooleanWorldState>(name: "treasure", conditions: .facts([(2, true)]), priority: 9),
            GOAPGoal<BooleanWorldState>(name: "door", conditions: .facts([(1, true)]), priority: 5),
            GOAPGoal<BooleanWorldState>(name: "wing", conditions: .facts([(3, true)]), priority: 7),
        ]
        let checking = GOAPPlanner<BooleanWorldState>()
        let searching = GOAPPlanner<BooleanWorldState>(checksReachability: false)
        for strategy in [GoalSelectionStrategy.priority, .maxUtility] {
            for planner in [checking, searching] {
                let chosen = planner.plan(from: room, goals: goals, actions: roomActions, selectingBy: strategy)
                XCTAssertEqual(chosen?.goal.name, "door", "\(strategy)")
                XCTAssertEqual(chosen?.plan.actions.map(\.name), ["find key", "open door"], "\(strategy)")
            }
            // The facts are gone through once for all three goals, and only
            // the door is searched for: the eight reads of the check, and
            // those of the one search.
            let door = reads { _ = searching.plan(from: room, goal: goals[1].conditions, actions: $0) }
            XCTAssertEqual(
                reads { _ = checking.plan(from: room, goals: goals, actions: $0, selectingBy: strategy) }, 8 + door,
                "\(strategy)"
            )
            // Without the check, two searches more, each through every state.
            XCTAssertEqual(
                reads { _ = searching.plan(from: room, goals: goals, actions: $0, selectingBy: strategy) }, door + 12 + 12,
                "\(strategy)"
            )
        }
        XCTAssertNil(checking.plan(from: room, goals: [goals[0], goals[2]], actions: roomActions))
    }

    /// A state type that says nothing about reachability gets every search.
    struct Plain: WorldState {
        var inner: BooleanWorldState
        func satisfies(_ conditions: BooleanWorldState) -> Bool { inner.satisfies(conditions) }
        func applying(_ effects: BooleanWorldState) -> Plain { Plain(inner: inner.applying(effects)) }
        func heuristicDistance(to conditions: BooleanWorldState) -> Int { inner.heuristicDistance(to: conditions) }
    }

    func testAStateTypeOfYourOwnIsSearchedAsBefore() {
        let actions = roomActions.map {
            BasicAction<Plain>(name: $0.name, cost: $0.cost, preconditions: $0.preconditions, effects: $0.effects)
        }
        let start = Plain(inner: room)
        XCTAssertNil(start.reachability(with: actions))
        let report = GOAPPlanner<Plain>().searchUnlessRuledOut(from: start, goal: .facts([(2, true)]), actions: actions)
        XCTAssertEqual(report.failure, .unreachable)
        XCTAssertEqual(report.statistics.expandedNodes, 3)
    }

    func testANumericGoalNoActionMovesTowardsTakesNoSearch() {
        let start: RichWorldState<Ship> = [.credits: 50, .fuel: 3, .docked: true]
        let actions = [
            ShipAction(name: "burn", preconditions: [.fuel: .atLeast(1)], effects: [.fuel: .subtract(1), .docked: false]),
            ShipAction(name: "dock", preconditions: [.docked: false], effects: [.docked: true]),
            ShipAction(name: "sell fuel", preconditions: [.fuel: .atLeast(1), .docked: true], effects: [.fuel: .subtract(1), .credits: .add(20)]),
        ]
        let planner = GOAPPlanner<RichWorldState<Ship>>()
        // Fuel only goes down.
        XCTAssertNil(planner.plan(from: start, goal: [.fuel: .atLeast(5)], actions: actions))
        let fuller = planner.searchUnlessRuledOut(from: start, goal: [.fuel: .atLeast(5)], actions: actions)
        XCTAssertEqual(fuller.failure, .unreachable)
        XCTAssertEqual(fuller.statistics.expandedNodes, 0)
        XCTAssertEqual(fuller.inapplicableActions, [])
        // Credits go up, so this one is searched for and found.
        let richer = planner.searchUnlessRuledOut(from: start, goal: [.credits: .atLeast(90)], actions: actions)
        XCTAssertEqual(richer.plan?.actions.map(\.name), ["sell fuel", "sell fuel"])
        // And this one is searched for in vain: three sales make 110 at most.
        let richest = planner.searchUnlessRuledOut(from: start, goal: [.credits: .atLeast(200)], actions: actions)
        XCTAssertEqual(richest.failure, .unreachable)
        XCTAssertGreaterThan(richest.statistics.expandedNodes, 0)
    }
}
