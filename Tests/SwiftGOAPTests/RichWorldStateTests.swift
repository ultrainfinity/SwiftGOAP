import XCTest
@testable import SwiftGOAP

/// The facts these tests are about: a few of each kind.
private enum Hero: Int, RichFact {
    case hasKey, flag, done
    case health, ammo, fuel, level, half, id, x, a, b, c, count, ratio, gold, stamina, heat
    case location, name, state

    var kind: FactKind {
        switch self {
        case .hasKey, .flag, .done: return .bool
        case .health, .ammo, .fuel, .level, .half, .id, .x, .a, .b, .c, .count, .ratio, .gold, .stamina, .heat:
            return .number
        case .location, .name, .state: return .text
        }
    }

    static let schema = RichSchema<Hero>()
}

private typealias State = RichWorldState<Hero>

final class RichWorldStateTests: XCTestCase {

    // MARK: - Conditions

    func testEqualityCondition() {
        let s: State = [.hasKey: true]
        XCTAssertTrue(s.satisfies([.hasKey: .equals(true)]))
        XCTAssertFalse(s.satisfies([.hasKey: .equals(false)]))
        // A bare value is "equals that value".
        XCTAssertTrue(s.satisfies([.hasKey: true]))
        XCTAssertFalse(s.satisfies([.hasKey: false]))
    }

    func testMissingFactDoesNotSatisfy() {
        let s = State()
        XCTAssertFalse(s.satisfies([.hasKey: .equals(true)]))
        XCTAssertFalse(s.satisfies([.hasKey: .equals(false)]))
    }

    func testAnUnknownFactSatisfiesNothingNotEvenNotEquals() {
        let s = State()
        XCTAssertFalse(s.satisfies([.hasKey: .notEquals(true)]))
        XCTAssertFalse(s.satisfies([.health: .notEquals(3)]))
        XCTAssertFalse(s.satisfies([.health: .lessThan(.infinity)]))
        XCTAssertFalse(s.satisfies([.name: .notEquals("nobody")]))
        XCTAssertEqual(s.heuristicDistance(to: [.hasKey: .notEquals(true), .health: .notEquals(3), .name: .notEquals("x")]), 3)
    }

    func testNumericComparisons() {
        let s: State = [.health: 50]
        XCTAssertTrue(s.satisfies([.health: .greaterThan(40)]))
        XCTAssertTrue(s.satisfies([.health: .greaterThanOrEqual(50)]))
        XCTAssertFalse(s.satisfies([.health: .greaterThan(50)]))
        XCTAssertTrue(s.satisfies([.health: .lessThanOrEqual(50)]))
        XCTAssertFalse(s.satisfies([.health: .lessThan(50)]))
        // The short names for the two thresholds.
        XCTAssertTrue(s.satisfies([.health: .atLeast(50)]))
        XCTAssertFalse(s.satisfies([.health: .atLeast(51)]))
        XCTAssertTrue(s.satisfies([.health: .atMost(50)]))
        XCTAssertFalse(s.satisfies([.health: .atMost(49)]))
    }

    func testStringEquality() {
        let s: State = [.location: "kitchen"]
        XCTAssertTrue(s.satisfies([.location: .equals("kitchen")]))
        XCTAssertFalse(s.satisfies([.location: .equals("garden")]))
        XCTAssertTrue(s.satisfies([.location: "kitchen"]))
    }

    func testEqualsMatchesAcrossIntegerAndReal() {
        let s: State = [.fuel: 6, .level: 2.0, .half: 2.5]
        XCTAssertTrue(s.satisfies([.fuel: .equals(6.0)]))
        XCTAssertTrue(s.satisfies([.level: .equals(2)]))
        XCTAssertFalse(s.satisfies([.half: .equals(2)]))
        XCTAssertFalse(s.satisfies([.fuel: .notEquals(6.0)]))
        XCTAssertTrue(s.satisfies([.half: .notEquals(2)]))
    }

    func testEqualsStaysExactWithinOneNumericCase() {
        // Adjacent integers beyond 2^53 collapse to one Double; same-case
        // comparison must not go through Double.
        let big = 9_007_199_254_740_993
        let s: State = [.id: .integer(big)]
        XCTAssertFalse(s.satisfies([.id: .equals(.integer(big - 1))]))
        XCTAssertTrue(s.satisfies([.id: .equals(.integer(big))]))
        XCTAssertTrue(s.satisfies([.id: .notEquals(.integer(big - 1))]))
    }

    func testNotEquals() {
        let s: State = [.state: "alive"]
        XCTAssertTrue(s.satisfies([.state: .notEquals("dead")]))
        XCTAssertFalse(s.satisfies([.state: .notEquals("alive")]))
    }

    func testHeuristicCountsUnsatisfied() {
        let s: State = [.a: 1, .b: 2, .c: 3]
        let conds: RichConditions<Hero> = [
            .a: .equals(.integer(1)),     // satisfied
            .b: .equals(.integer(99)),    // not satisfied
            .c: .greaterThan(100),        // not satisfied
        ]
        XCTAssertEqual(s.heuristicDistance(to: conds), 2)
        XCTAssertEqual(s.heuristicDistance(to: [:]), 0)
        XCTAssertTrue(s.satisfies([:]))
    }

    // MARK: - Effects

    func testApplyingSet() {
        let s: State = [.health: 50]
        let next = s.applying([.health: .set(.integer(100))])
        XCTAssertEqual(next[.health], .integer(100))
        // A bare value is "set to that value".
        XCTAssertEqual(s.applying([.health: 7])[.health], .integer(7))
        XCTAssertEqual(s.applying([.hasKey: true, .name: "Ada"]).values, [.health: 50, .hasKey: true, .name: "Ada"])
        // The state the effects were applied to is as it was.
        XCTAssertEqual(s[.health], .integer(50))
    }

    func testApplyingAddPreservesInteger() {
        let s: State = [.ammo: 5]
        XCTAssertEqual(s.applying([.ammo: .add(3)])[.ammo], .integer(8))
    }

    func testApplyingAddPromotesToReal() {
        let s: State = [.x: 5]
        XCTAssertEqual(s.applying([.x: .add(0.5)])[.x], .real(5.5))
    }

    func testApplyingSubtract() {
        let s: State = [.ammo: 10]
        XCTAssertEqual(s.applying([.ammo: .subtract(3)])[.ammo], .integer(7))
    }

    func testApplyingMultipleEffects() {
        let s: State = [.a: 1, .b: 2]
        let next = s.applying([
            .a: .add(10),
            .b: .set(.integer(99)),
            .done: .set(.bool(true)),
        ])
        XCTAssertEqual(next[.a], .integer(11))
        XCTAssertEqual(next[.b], .integer(99))
        XCTAssertEqual(next[.done], .bool(true))
    }

    func testSettingAnUnknownFactMakesItKnown() {
        // The documented way to bring a number into being before adding to it.
        let s = State()
            .applying([.x: .set(.integer(0))])
            .applying([.x: .add(7)])
        XCTAssertEqual(s[.x], .integer(7))
        // Adding to an unknown fact, or to one of another kind, stops the
        // program; that cannot be shown in a test that has to go on.
    }

    // MARK: - Deltas an Int cannot hold

    func testWholeDeltaTooLargeForAnIntMakesTheFactReal() {
        let state: State = [.gold: 0]
        XCTAssertEqual(state.applying([.gold: .add(1e20)])[.gold], .real(1e20))
        XCTAssertEqual(state.applying([.gold: .subtract(1e20)])[.gold], .real(-1e20))
    }

    func testSumThatOverflowsMakesTheFactReal() {
        let top: State = [.gold: .integer(.max)]
        let bottom: State = [.gold: .integer(.min)]

        XCTAssertEqual(top.applying([.gold: .add(1)])[.gold], .real(Double(Int.max) + 1))
        XCTAssertEqual(bottom.applying([.gold: .subtract(1)])[.gold], .real(Double(Int.min) - 1))
        // Right at the edge the sum still fits and stays an integer.
        XCTAssertEqual(top.applying([.gold: .subtract(1)])[.gold], .integer(.max - 1))
        XCTAssertEqual(bottom.applying([.gold: .add(1)])[.gold], .integer(.min + 1))
    }

    func testInfiniteAndNaNDeltasMakeTheFactReal() {
        let state: State = [.gold: 7]
        XCTAssertEqual(state.applying([.gold: .add(.infinity)])[.gold], .real(.infinity))
        XCTAssertEqual(state.applying([.gold: .subtract(.infinity)])[.gold], .real(-.infinity))
        guard case .real(let value)? = state.applying([.gold: .add(.nan)])[.gold] else {
            return XCTFail("expected a real fact")
        }
        XCTAssertTrue(value.isNaN)
    }

    func testNegativeZeroIsAWholeDelta() {
        let state: State = [.gold: 7]
        XCTAssertEqual(state.applying([.gold: .add(-0.0)])[.gold], .integer(7))
    }

    func testWholeNumberAcceptsExactlyWhatAnIntHolds() {
        XCTAssertEqual(StateValue.wholeNumber(3), 3)
        XCTAssertEqual(StateValue.wholeNumber(-3), -3)
        XCTAssertEqual(StateValue.wholeNumber(0), 0)
        XCTAssertEqual(StateValue.wholeNumber(-0.0), 0)
        XCTAssertNil(StateValue.wholeNumber(2.5))
        XCTAssertNil(StateValue.wholeNumber(-0.5))
        XCTAssertNil(StateValue.wholeNumber(.infinity))
        XCTAssertNil(StateValue.wholeNumber(-.infinity))
        XCTAssertNil(StateValue.wholeNumber(.nan))
        XCTAssertNil(StateValue.wholeNumber(.leastNonzeroMagnitude))

        // The edges of Int: -2^(n-1) fits, 2^(n-1) does not.
        let limit = Double(Int.max / 2 + 1) * 2
        XCTAssertEqual(StateValue.wholeNumber(-limit), .min)
        XCTAssertNil(StateValue.wholeNumber(limit))
        XCTAssertNil(StateValue.wholeNumber(-limit.nextUp.magnitude * 2))
        // The largest double below the limit is a whole number that fits.
        let justBelow = limit.nextDown
        XCTAssertEqual(StateValue.wholeNumber(justBelow).map(Double.init), justBelow)
        XCTAssertNil(StateValue.wholeNumber((-limit).nextDown))
    }

    // MARK: - Reading and changing facts

    func testStateValueLiteralsCompile() {
        let s: State = [.flag: true, .count: 5, .ratio: 0.5, .name: "spam"]
        XCTAssertEqual(s[.flag], .bool(true))
        XCTAssertEqual(s[.count], .integer(5))
        XCTAssertEqual(s[.ratio], .real(0.5))
        XCTAssertEqual(s[.name], .text("spam"))
    }

    func testTypedAccessorsReadEachKind() {
        let s: State = [.flag: true, .count: 5, .ratio: 0.5, .name: "spam"]
        XCTAssertEqual(s.bool(.flag), true)
        XCTAssertEqual(s.number(.count), 5)
        XCTAssertEqual(s.integer(.count), 5)
        XCTAssertEqual(s.number(.ratio), 0.5)
        XCTAssertEqual(s.text(.name), "spam")
        // A real has no integer; an unknown fact has nothing.
        XCTAssertNil(s.integer(.ratio))
        XCTAssertNil(s.bool(.hasKey))
        XCTAssertNil(s.number(.health))
        XCTAssertNil(s.text(.location))
        // An accessor for another kind than the fact's answers `nil`.
        XCTAssertNil(s.bool(.count))
        XCTAssertNil(s.number(.flag))
        XCTAssertNil(s.text(.count))
    }

    func testSubscriptSetsAndForgetsFacts() {
        var s = State()
        XCTAssertNil(s[.health])
        s[.health] = 10
        s[.hasKey] = true
        s[.name] = "Ada"
        XCTAssertEqual(s.values, [.health: 10, .hasKey: true, .name: "Ada"])
        s[.health] = 2.5
        XCTAssertEqual(s[.health], .real(2.5))

        s[.health] = nil
        s[.hasKey] = nil
        s[.name] = nil
        XCTAssertEqual(s.values, [:])
        // Having held facts and forgotten them, it is the empty state again.
        XCTAssertEqual(s, State())
        XCTAssertEqual(s.hashValue, State().hashValue)
    }

    func testChangingACopyLeavesTheOriginalAlone() {
        let original: State = [.health: 10, .name: "Ada", .hasKey: true]
        var copy = original
        copy[.health] = 11
        copy[.name] = "Bob"
        copy[.hasKey] = false
        XCTAssertEqual(original.values, [.health: 10, .name: "Ada", .hasKey: true])
        XCTAssertEqual(copy.values, [.health: 11, .name: "Bob", .hasKey: false])
        XCTAssertNotEqual(original, copy)
    }

    func testInitialisersAgree() {
        let literal: State = [.health: 10, .hasKey: true]
        let dictionary = State([.health: 10, .hasKey: true])
        var built = State()
        built[.hasKey] = true
        built[.health] = 10
        XCTAssertEqual(literal, dictionary)
        XCTAssertEqual(literal, built)
        XCTAssertEqual(Set([literal, dictionary, built]).count, 1)
    }

    // MARK: - Equality and hashing

    func testAnIntegerAndTheSameRealAreDifferentStates() {
        let integer: State = [.fuel: 6]
        let real: State = [.fuel: 6.0]
        XCTAssertNotEqual(integer, real)
        XCTAssertEqual(Set([integer, real]).count, 2)
        // …though a condition takes them for the same number.
        XCTAssertTrue(integer.satisfies([.fuel: .equals(6.0)]))
        XCTAssertTrue(real.satisfies([.fuel: .equals(6)]))
    }

    func testUnknownIsNotFalseOrZeroOrEmpty() {
        XCTAssertNotEqual(State(), [.hasKey: false])
        XCTAssertNotEqual(State(), [.health: 0])
        XCTAssertNotEqual(State(), [.name: ""])
        XCTAssertEqual(Set<State>([State(), [.hasKey: false], [.health: 0], [.health: 0.0], [.name: ""]]).count, 5)
    }

    func testNegativeZeroIsZero() {
        let negative: State = [.x: -0.0]
        let positive: State = [.x: 0.0]
        XCTAssertEqual(negative, positive)
        XCTAssertEqual(negative.hashValue, positive.hashValue)
        // It is stored as zero, and reads back as zero.
        XCTAssertEqual(negative.number(.x)?.sign, .plus)
        XCTAssertTrue(negative.satisfies([.x: .equals(0.0)]))
    }

    /// A state holding a NaN is equal to itself. With the dictionary-backed
    /// state it was not, and a search that reached one could not find it
    /// again in its own tables.
    func testAStateHoldingNaNEqualsItself() {
        let state: State = [.x: .real(.nan), .health: 3]
        let other: State = [.x: .real(-.nan), .health: 3]
        XCTAssertEqual(state, state)
        XCTAssertEqual(state, other)
        XCTAssertEqual(state.hashValue, other.hashValue)
        XCTAssertEqual(Set([state, other]).count, 1)
        XCTAssertEqual([state: 1][other], 1)
        // The NaN itself is still not equal to anything, as a condition sees it.
        XCTAssertFalse(state.satisfies([.x: .equals(.real(.nan))]))
        XCTAssertTrue(state.satisfies([.x: .notEquals(.real(.nan))]))
        XCTAssertFalse(state.satisfies([.x: .lessThan(.infinity)]))
        XCTAssertTrue(state.number(.x)?.isNaN == true)
    }

    func testASearchThatMeetsNaNEnds() {
        // Infinity minus infinity is NaN; after that every step gives the
        // same state again, and the search has to know it has been there.
        let spoil = BasicAction<State>(name: "spoil", preconditions: [:], effects: [.x: .subtract(.infinity)])
        let report = GOAPPlanner<State>(maxNodes: 50).search(
            from: [.x: .real(.infinity)], goal: [.x: .equals(1)], actions: [spoil]
        )
        XCTAssertEqual(report.failure, .unreachable)
        XCTAssertEqual(report.statistics.reachedStates, 2)
    }

    // MARK: - Conditions and effects as values

    func testConditionsAreEqualWhateverOrderTheyWereWrittenIn() {
        let one: RichConditions<Hero> = [.health: .atLeast(3), .hasKey: true, .name: "Ada", .gold: .equals(2)]
        let other: RichConditions<Hero> = [.name: "Ada", .gold: .equals(2), .hasKey: true, .health: .atLeast(3)]
        XCTAssertEqual(one, other)
        XCTAssertEqual(one.hashValue, other.hashValue)
        XCTAssertEqual(one, RichConditions([.health: .atLeast(3), .hasKey: true, .name: "Ada", .gold: .equals(2)]))
        XCTAssertNotEqual(one, [.health: .atLeast(4), .hasKey: true, .name: "Ada", .gold: .equals(2)])
        XCTAssertNotEqual(one, [.health: .atLeast(3), .hasKey: false, .name: "Ada", .gold: .equals(2)])
        XCTAssertNotEqual(one, [.health: .atLeast(3), .hasKey: true, .name: "Bob", .gold: .equals(2)])
        XCTAssertNotEqual(one, [.health: .atLeast(3), .hasKey: true, .name: "Ada"])
        XCTAssertEqual(one.count, 4)
        XCTAssertFalse(one.isEmpty)
        XCTAssertTrue(RichConditions<Hero>().isEmpty)
        XCTAssertEqual(RichConditions<Hero>(), [:])
    }

    func testEffectsAreEqualWhateverOrderTheyWereWrittenIn() {
        let one: RichEffects<Hero> = [.health: .add(3), .hasKey: true, .name: "Ada", .gold: .subtract(2)]
        let other: RichEffects<Hero> = [.gold: .subtract(2), .name: "Ada", .hasKey: true, .health: .add(3)]
        XCTAssertEqual(one, other)
        XCTAssertEqual(one.hashValue, other.hashValue)
        XCTAssertNotEqual(one, [.health: .add(4), .hasKey: true, .name: "Ada", .gold: .subtract(2)])
        XCTAssertNotEqual(one, [.health: .add(3), .hasKey: false, .name: "Ada", .gold: .subtract(2)])
        XCTAssertNotEqual(one, [.health: .add(3), .hasKey: true, .name: "Bob", .gold: .subtract(2)])
        XCTAssertNotEqual(one, [.health: .add(3), .hasKey: true, .name: "Ada"])
        XCTAssertEqual(one.count, 4)
        XCTAssertTrue(RichEffects<Hero>().isEmpty)
    }

    func testConditionsAndEffectsReadBackAsWritten() {
        let needs: RichConditions<Hero> = [
            .hasKey: true, .flag: .notEquals(true), .health: .atLeast(3), .gold: .notEquals(2),
            .ratio: .lessThan(0.5), .name: "Ada", .state: .notEquals("dead"),
        ]
        XCTAssertEqual(needs.conditions, [
            // A flag that must not be true must be false: unknown fails both.
            .hasKey: .equals(true), .flag: .equals(false), .health: .greaterThanOrEqual(3),
            .gold: .notEquals(2), .ratio: .lessThan(0.5), .name: .equals("Ada"), .state: .notEquals("dead"),
        ])
        let gives: RichEffects<Hero> = [
            .hasKey: false, .health: .add(3), .gold: .subtract(2), .ratio: 0.5, .count: 4, .name: "Bob",
        ]
        XCTAssertEqual(gives.effects, [
            .hasKey: .set(false), .health: .add(3), .gold: .subtract(2), .ratio: .set(0.5), .count: .set(4),
            .name: .set("Bob"),
        ])
    }

    func testAGoalWhoseConditionsChangedIsNoticedByTheAgent() {
        // `setGoals` tells a rewritten goal from an unchanged one by
        // comparing conditions, so they have to compare.
        let patrol = BasicAction<State>(name: "walk", preconditions: [:], effects: [.x: .add(1)])
        var agent = GOAPAgent(goals: [GOAPGoal(name: "far", conditions: [.x: .atLeast(3)])], actions: [patrol])
        XCTAssertEqual(agent.update(observing: [.x: 0]).search, .firstUpdate)
        // The same goal again: nothing to look into.
        agent.setGoals([GOAPGoal(name: "far", conditions: [.x: .atLeast(3)])])
        XCTAssertNil(agent.update(observing: [.x: 0]).search)
        // The goal asks for more: the plan is made again.
        agent.setGoals([GOAPGoal(name: "far", conditions: [.x: .atLeast(5)])])
        XCTAssertEqual(agent.update(observing: [.x: 0]).search, .configurationChanged)
        XCTAssertEqual(agent.plan?.count, 5)
    }

    // MARK: - Pinning

    func testPinningReadsTheStateTheEffectsLeft() {
        let state: State = [.hasKey: true, .health: 12, .gold: 2.5, .ammo: 4, .name: "Ada"]
        let pinned = state.conditions(pinning: [
            .hasKey: true, .health: .add(2), .gold: .subtract(1), .ammo: 4, .name: "Ada",
        ])
        XCTAssertEqual(pinned.conditions, [
            .hasKey: .equals(true),
            // Added to: at least what was reached. Subtracted from: at most.
            .health: .greaterThanOrEqual(12), .gold: .lessThanOrEqual(2.5),
            .ammo: .equals(4), .name: .equals("Ada"),
        ])
        XCTAssertTrue(state.satisfies(pinned))
        // A negative amount turns the bound round.
        XCTAssertEqual(
            state.conditions(pinning: [.health: .add(-2), .gold: .subtract(-1)]).conditions,
            [.health: .lessThanOrEqual(12), .gold: .greaterThanOrEqual(2.5)]
        )
    }

    // MARK: - Planning

    func testPlanningThroughNumericEffectsIsUnchanged() {
        // The whole-number path the planner takes on every numeric step.
        let mine = BasicAction<State>(
            name: "mine", cost: 1,
            preconditions: [.stamina: .atLeast(1)],
            effects: [.gold: .add(1), .stamina: .subtract(1), .heat: .add(0.5)]
        )
        let plan = GOAPPlanner<State>().plan(
            from: [.gold: 0, .stamina: 5, .heat: 0.0],
            goal: [.gold: .atLeast(3)],
            actions: [mine]
        )

        XCTAssertEqual(plan?.count, 3)
        XCTAssertEqual(plan?.states.last?[.gold], .integer(3))
        XCTAssertEqual(plan?.states.last?[.stamina], .integer(2))
        XCTAssertEqual(plan?.states.last?[.heat], .real(1.5))
    }

    func testAHierarchyPlansOverNumbersThroughItsDefaultSubGoal() {
        // "stock up" is a sub-planner whose sub-goal is its own effects,
        // pinned: ammo raised by 2 means "at least what that comes to".
        let load = BasicAction<State>(name: "load", preconditions: [.hasKey: true], effects: [.ammo: .add(1)])
        let unlock = BasicAction<State>(name: "unlock", preconditions: [.hasKey: false], effects: [.hasKey: true])
        let stockUp = GOAPSubPlanner<BasicAction<State>>(
            name: "stockUp", cost: 2,
            preconditions: [:],
            effects: [.ammo: .add(2)],
            children: [.primitive(load), .primitive(unlock)]
        )
        let fire = BasicAction<State>(
            name: "fire", preconditions: [.ammo: .atLeast(2)], effects: [.ammo: .subtract(2), .done: true]
        )
        let result = GOAPPlanner<State>().planHierarchically(
            from: [.ammo: 0, .hasKey: false, .done: false],
            goal: [.done: true],
            tasks: [.subPlanner(stockUp), .primitive(fire)]
        )
        guard case .success(let plan) = result else { return XCTFail("no plan: \(result)") }
        XCTAssertEqual(plan.flattened.actions.map(\.name), ["unlock", "load", "load", "fire"])
        XCTAssertEqual(plan.flattened.states.last?.values, [.ammo: 0, .hasKey: true, .done: true])
    }

    func testAnAgentRunsAnErrandOverNumbers() {
        let walk = BasicAction<State>(name: "walk", preconditions: [.stamina: .atLeast(1)], effects: [.x: .add(1), .stamina: .subtract(1)])
        let rest = BasicAction<State>(name: "rest", cost: 3, preconditions: [.stamina: .atMost(0)], effects: [.stamina: 2])
        var agent = GOAPAgent(goals: [GOAPGoal(name: "there", conditions: [.x: .atLeast(4)])], actions: [walk, rest])
        var world: State = [.x: 0, .stamina: 2]
        var done: [String] = []
        for _ in 0..<20 {
            guard let action = agent.update(observing: world).current else { break }
            world = world.applying(action.effects)
            done.append(action.name)
        }
        XCTAssertEqual(done, ["walk", "walk", "rest", "walk", "walk"])
        XCTAssertEqual(agent.status, .idle)
        XCTAssertEqual(agent.diagnostics.searchCount, 1)
    }

    // MARK: - A schema larger than a word

    /// Facts of every kind beyond the 32nd, 64th and 128th place: the first
    /// are tested in a half-word, the next in the state's own two words, the
    /// rest in its storage. `MixedFact` is 192 facts, half of them boolean.
    func testFactsBeyondTheFirstWordBehaveAsTheFirstOnesDo() {
        typealias Wide = RichWorldState<MixedFact>
        let schema = MixedFact.schema
        let booleans = MixedFact.allCases.filter { $0.kind == .bool }
        let numbers = MixedFact.allCases.filter { $0.kind == .number }
        let texts = MixedFact.allCases.filter { $0.kind == .text }
        // More booleans than the state's own two words hold, so some of
        // them, and every number and text, are in its storage.
        XCTAssertEqual(booleans.count, 100)
        XCTAssertEqual(booleans.count + numbers.count + texts.count, MixedProblem.schemaSize)
        // Booleans come first in the layout, in the order of their numbers;
        // then the numbers; then the texts.
        XCTAssertEqual(booleans.map { schema.place(of: $0).dense }, Array(0..<100))
        XCTAssertEqual(numbers.map { schema.place(of: $0).dense }, Array(100..<(100 + numbers.count)))
        XCTAssertEqual(texts.map { schema.place(of: $0).dense }, Array((100 + numbers.count)..<MixedProblem.schemaSize))

        var state = Wide()
        var expected: [MixedFact: StateValue] = [:]
        for (index, fact) in MixedFact.allCases.enumerated() where index % 3 != 0 {
            switch fact.kind {
            case .bool: expected[fact] = .bool(index % 2 == 0)
            case .number: expected[fact] = index % 2 == 0 ? .integer(index) : .real(Double(index) / 2)
            case .text: expected[fact] = .text("t\(index)")
            }
            state[fact] = expected[fact]
        }
        XCTAssertEqual(state.values, expected)
        XCTAssertEqual(state, Wide(expected))
        XCTAssertEqual(state.hashValue, Wide(expected).hashValue)

        // Each fact alone: as asked, not as asked, and changed.
        for fact in MixedFact.allCases {
            let value = expected[fact]
            let other: StateValue
            switch fact.kind {
            case .bool: other = .bool(value != .bool(true))
            case .number: other = .integer(-1)
            case .text: other = .text("other")
            }
            if let value {
                XCTAssertTrue(state.satisfies([fact: .equals(value)]), "\(fact.rawValue)")
                XCTAssertFalse(state.satisfies([fact: .equals(other)]), "\(fact.rawValue)")
                XCTAssertEqual(state.heuristicDistance(to: [fact: .equals(other)]), 1)
            } else {
                XCTAssertFalse(state.satisfies([fact: .equals(other)]), "\(fact.rawValue)")
                XCTAssertFalse(state.satisfies([fact: .notEquals(other)]), "\(fact.rawValue)")
            }
            let changed = state.applying([fact: .set(other)])
            var after = expected
            after[fact] = other
            XCTAssertEqual(changed.values, after, "\(fact.rawValue)")
            XCTAssertEqual(changed, Wide(after), "\(fact.rawValue)")
            XCTAssertEqual(changed.hashValue, Wide(after).hashValue, "\(fact.rawValue)")
            XCTAssertEqual(changed.conditions(pinning: [fact: .set(other)]).conditions, [fact: .equals(other)])
            XCTAssertEqual(state.values, expected, "the state changed under its copy")
        }

        // Many at once, from every part of the layout.
        let everyTenth = MixedFact.allCases.enumerated().filter { $0.offset % 10 == 1 }.map(\.element)
        var conditions: [MixedFact: StateCondition] = [:]
        var effects: [MixedFact: StateEffect] = [:]
        for fact in everyTenth {
            guard let value = expected[fact] else { continue }
            conditions[fact] = .equals(value)
            effects[fact] = .set(value)
        }
        XCTAssertGreaterThan(conditions.count, 10)
        XCTAssertTrue(state.satisfies(RichConditions(conditions)))
        XCTAssertEqual(RichConditions(conditions).conditions, conditions)
        XCTAssertEqual(RichEffects(effects).effects, effects)
        XCTAssertEqual(Wide().applying(RichEffects(effects)).values, expected.filter { effects[$0.key] != nil })
        XCTAssertEqual(Wide().heuristicDistance(to: RichConditions(conditions)), conditions.count)
    }

    // MARK: - Printing

    func testAStatePrintsItsKnownFactsByName() {
        let state: State = [.health: 3, .hasKey: true, .name: "Ada"]
        var dumped = ""
        dump(state, to: &dumped)
        XCTAssertTrue(dumped.contains("hasKey"))
        XCTAssertTrue(dumped.contains("health"))
        XCTAssertTrue(dumped.contains("Ada"))
        XCTAssertFalse(dumped.contains("storage"))
        XCTAssertEqual("\(RichConditions<Hero>([.health: .atLeast(3), .hasKey: true]))", "[hasKey: equals(SwiftGOAP.StateValue.bool(true)), health: greaterThanOrEqual(3.0)]")
    }
}
