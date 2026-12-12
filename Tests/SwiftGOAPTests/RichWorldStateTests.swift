import XCTest
@testable import SwiftGOAP

final class RichWorldStateTests: XCTestCase {
    func testEqualityCondition() {
        let s = RichWorldState(["hasKey": true])
        XCTAssertTrue(s.satisfies(["hasKey": .equals(true)]))
        XCTAssertFalse(s.satisfies(["hasKey": .equals(false)]))
    }

    func testMissingFactDoesNotSatisfy() {
        let s = RichWorldState([:])
        XCTAssertFalse(s.satisfies(["hasKey": .equals(true)]))
    }

    func testNumericComparisons() {
        let s = RichWorldState(["health": 50])
        XCTAssertTrue(s.satisfies(["health": .greaterThan(40)]))
        XCTAssertTrue(s.satisfies(["health": .greaterThanOrEqual(50)]))
        XCTAssertFalse(s.satisfies(["health": .greaterThan(50)]))
        XCTAssertTrue(s.satisfies(["health": .lessThanOrEqual(50)]))
        XCTAssertFalse(s.satisfies(["health": .lessThan(50)]))
    }

    func testStringEquality() {
        let s = RichWorldState(["location": "kitchen"])
        XCTAssertTrue(s.satisfies(["location": .equals("kitchen")]))
        XCTAssertFalse(s.satisfies(["location": .equals("garden")]))
    }

    func testEqualsMatchesAcrossIntegerAndReal() {
        let s = RichWorldState(["fuel": 6, "level": 2.0, "half": 2.5])
        XCTAssertTrue(s.satisfies(["fuel": .equals(6.0)]))
        XCTAssertTrue(s.satisfies(["level": .equals(2)]))
        XCTAssertFalse(s.satisfies(["half": .equals(2)]))
        XCTAssertFalse(s.satisfies(["fuel": .notEquals(6.0)]))
        XCTAssertTrue(s.satisfies(["half": .notEquals(2)]))
    }

    func testEqualsStaysExactWithinOneNumericCase() {
        // Adjacent integers beyond 2^53 collapse to one Double; same-case
        // comparison must not go through Double.
        let big = 9_007_199_254_740_993
        let s = RichWorldState(["id": .integer(big)])
        XCTAssertFalse(s.satisfies(["id": .equals(.integer(big - 1))]))
        XCTAssertTrue(s.satisfies(["id": .equals(.integer(big))]))
    }

    func testEqualsDoesNotMixNumbersWithOtherKinds() {
        let s = RichWorldState(["flag": true, "name": "1"])
        XCTAssertFalse(s.satisfies(["flag": .equals(1)]))
        XCTAssertFalse(s.satisfies(["name": .equals(1)]))
    }

    func testNotEquals() {
        let s = RichWorldState(["state": "alive"])
        XCTAssertTrue(s.satisfies(["state": .notEquals("dead")]))
        XCTAssertFalse(s.satisfies(["state": .notEquals("alive")]))
    }

    func testApplyingSet() {
        let s = RichWorldState(["health": 50])
        let next = s.applying(["health": .set(.integer(100))])
        XCTAssertEqual(next.values["health"], .integer(100))
    }

    func testApplyingAddPreservesInteger() {
        let s = RichWorldState(["ammo": 5])
        let next = s.applying(["ammo": .add(3)])
        XCTAssertEqual(next.values["ammo"], .integer(8))
    }

    func testApplyingAddPromotesToReal() {
        let s = RichWorldState(["x": 5])
        let next = s.applying(["x": .add(0.5)])
        XCTAssertEqual(next.values["x"], .real(5.5))
    }

    func testApplyingSubtract() {
        let s = RichWorldState(["ammo": 10])
        let next = s.applying(["ammo": .subtract(3)])
        XCTAssertEqual(next.values["ammo"], .integer(7))
    }

    func testApplyingMultipleEffects() {
        let s = RichWorldState(["a": 1, "b": 2])
        let next = s.applying([
            "a": .add(10),
            "b": .set(.integer(99)),
            "c": .set(.bool(true))
        ])
        XCTAssertEqual(next.values["a"], .integer(11))
        XCTAssertEqual(next.values["b"], .integer(99))
        XCTAssertEqual(next.values["c"], .bool(true))
    }

    func testHeuristicCountsUnsatisfied() {
        let s = RichWorldState(["a": 1, "b": 2, "c": 3])
        let conds: [String: StateCondition] = [
            "a": .equals(.integer(1)),     // satisfied
            "b": .equals(.integer(99)),    // not satisfied
            "c": .greaterThan(100)         // not satisfied
        ]
        XCTAssertEqual(s.heuristicDistance(to: conds), 2)
    }

    func testStateValueLiteralsCompile() {
        let s = RichWorldState([
            "flag": true,
            "count": 5,
            "ratio": 0.5,
            "name": "spam"
        ])
        XCTAssertEqual(s.values["flag"], .bool(true))
        XCTAssertEqual(s.values["count"], .integer(5))
        XCTAssertEqual(s.values["ratio"], .real(0.5))
        XCTAssertEqual(s.values["name"], .text("spam"))
    }

    // MARK: - Numeric effects must be applied to numeric facts only

    func testAddRequiresNumericFact() {
        // Positive case: integer fact, .add stays valid.
        let s1 = RichWorldState(["x": 5])
        XCTAssertEqual(s1.applying(["x": .add(3)]).values["x"], .integer(8))

        // Positive case: .set first, .add second works (the documented pattern
        // for initializing-then-incrementing).
        let s2 = RichWorldState([:])
            .applying(["x": .set(.integer(0))])
            .applying(["x": .add(7)])
        XCTAssertEqual(s2.values["x"], .integer(7))

        // Negative cases trigger preconditionFailure and aren't testable in
        // XCTest without subprocess tricks. The contract: .add/.subtract on a
        // missing key or on a .bool/.text fact traps. Documented in
        // StateEffect's docstring.
    }

    // MARK: - Deltas an Int cannot hold

    func testWholeDeltaTooLargeForAnIntMakesTheFactReal() {
        let state = RichWorldState(["gold": 0])

        XCTAssertEqual(state.applying(["gold": .add(1e20)]).values["gold"], .real(1e20))
        XCTAssertEqual(state.applying(["gold": .subtract(1e20)]).values["gold"], .real(-1e20))
    }

    func testSumThatOverflowsMakesTheFactReal() {
        let top = RichWorldState(["gold": .integer(.max)])
        let bottom = RichWorldState(["gold": .integer(.min)])

        XCTAssertEqual(top.applying(["gold": .add(1)]).values["gold"], .real(Double(Int.max) + 1))
        XCTAssertEqual(bottom.applying(["gold": .subtract(1)]).values["gold"], .real(Double(Int.min) - 1))
        // Right at the edge the sum still fits and stays an integer.
        XCTAssertEqual(top.applying(["gold": .subtract(1)]).values["gold"], .integer(.max - 1))
        XCTAssertEqual(bottom.applying(["gold": .add(1)]).values["gold"], .integer(.min + 1))
    }

    func testInfiniteAndNaNDeltasMakeTheFactReal() {
        let state = RichWorldState(["gold": 7])

        XCTAssertEqual(state.applying(["gold": .add(.infinity)]).values["gold"], .real(.infinity))
        XCTAssertEqual(state.applying(["gold": .subtract(.infinity)]).values["gold"], .real(-.infinity))
        guard case .real(let value)? = state.applying(["gold": .add(.nan)]).values["gold"] else {
            return XCTFail("expected a real fact")
        }
        XCTAssertTrue(value.isNaN)
    }

    func testNegativeZeroIsAWholeDelta() {
        let state = RichWorldState(["gold": 7])
        XCTAssertEqual(state.applying(["gold": .add(-0.0)]).values["gold"], .integer(7))
    }

    func testWholeNumberAcceptsExactlyWhatAnIntHolds() {
        XCTAssertEqual(RichWorldState.wholeNumber(3), 3)
        XCTAssertEqual(RichWorldState.wholeNumber(-3), -3)
        XCTAssertEqual(RichWorldState.wholeNumber(0), 0)
        XCTAssertEqual(RichWorldState.wholeNumber(-0.0), 0)
        XCTAssertNil(RichWorldState.wholeNumber(2.5))
        XCTAssertNil(RichWorldState.wholeNumber(-0.5))
        XCTAssertNil(RichWorldState.wholeNumber(.infinity))
        XCTAssertNil(RichWorldState.wholeNumber(-.infinity))
        XCTAssertNil(RichWorldState.wholeNumber(.nan))
        XCTAssertNil(RichWorldState.wholeNumber(.leastNonzeroMagnitude))

        // The edges of Int: -2^(n-1) fits, 2^(n-1) does not.
        let limit = Double(Int.max / 2 + 1) * 2
        XCTAssertEqual(RichWorldState.wholeNumber(-limit), .min)
        XCTAssertNil(RichWorldState.wholeNumber(limit))
        XCTAssertNil(RichWorldState.wholeNumber(-limit.nextUp.magnitude * 2))
        // The largest double below the limit is a whole number that fits.
        let justBelow = limit.nextDown
        XCTAssertEqual(RichWorldState.wholeNumber(justBelow).map(Double.init), justBelow)
        XCTAssertNil(RichWorldState.wholeNumber((-limit).nextDown))
    }

    func testPlanningThroughNumericEffectsIsUnchanged() {
        // The whole-number path the planner takes on every numeric step.
        let mine = BasicAction<RichWorldState>(
            name: "mine", cost: 1,
            preconditions: ["stamina": .greaterThanOrEqual(1)],
            effects: ["gold": .add(1), "stamina": .subtract(1), "heat": .add(0.5)]
        )
        let plan = GOAPPlanner<RichWorldState>().plan(
            from: RichWorldState(["gold": 0, "stamina": 5, "heat": 0.0]),
            goal: ["gold": .greaterThanOrEqual(3)],
            actions: [mine]
        )

        XCTAssertEqual(plan?.count, 3)
        XCTAssertEqual(plan?.states.last?.values["gold"], .integer(3))
        XCTAssertEqual(plan?.states.last?.values["stamina"], .integer(2))
        XCTAssertEqual(plan?.states.last?.values["heat"], .real(1.5))
    }
}
