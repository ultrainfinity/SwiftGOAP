import XCTest
@testable import SwiftGOAP

final class BooleanWorldStateTests: XCTestCase {
    func testSetGet() {
        var s = BooleanWorldState()
        s.set(0, to: true)
        s.set(3, to: false)
        XCTAssertEqual(s.get(0), true)
        XCTAssertEqual(s.get(3), false)
        XCTAssertNil(s.get(5))
    }

    func testClear() {
        var s = BooleanWorldState()
        s.set(2, to: true)
        XCTAssertEqual(s.get(2), true)
        s.clear(2)
        XCTAssertNil(s.get(2))
    }

    func testFactsConvenience() {
        let s = BooleanWorldState.facts([(0, true), (1, false), (2, true)])
        XCTAssertEqual(s.get(0), true)
        XCTAssertEqual(s.get(1), false)
        XCTAssertEqual(s.get(2), true)
        XCTAssertNil(s.get(3))
    }

    func testSatisfiesEmptyConditions() {
        let s = BooleanWorldState.facts([(0, true)])
        let cond = BooleanWorldState()
        XCTAssertTrue(s.satisfies(cond))
    }

    func testSatisfiesMatching() {
        let s = BooleanWorldState.facts([(0, true), (1, true), (2, false)])
        let cond = BooleanWorldState.facts([(0, true), (2, false)])
        XCTAssertTrue(s.satisfies(cond))
    }

    func testSatisfiesMismatch() {
        let s = BooleanWorldState.facts([(0, true)])
        let cond = BooleanWorldState.facts([(0, false)])
        XCTAssertFalse(s.satisfies(cond))
    }

    func testSatisfiesIgnoresDontCareBits() {
        let s = BooleanWorldState.facts([(0, true), (5, true)])
        let cond = BooleanWorldState.facts([(0, true)])
        XCTAssertTrue(s.satisfies(cond), "bit 5 is don't-care for the condition")
    }

    func testApplyingEffectsChangesOnlyMaskedBits() {
        var s = BooleanWorldState.facts([(0, true), (1, true)])
        let effects = BooleanWorldState.facts([(0, false)])
        s = s.applying(effects)
        XCTAssertEqual(s.get(0), false)
        XCTAssertEqual(s.get(1), true, "bit 1 should be untouched")
    }

    func testApplyingMergesMasks() {
        let s = BooleanWorldState.facts([(0, true)])
        let effects = BooleanWorldState.facts([(5, true)])
        let next = s.applying(effects)
        XCTAssertEqual(next.get(0), true)
        XCTAssertEqual(next.get(5), true)
    }

    func testHeuristicDistance() {
        let s = BooleanWorldState.facts([(0, false), (1, false), (2, false)])
        let cond = BooleanWorldState.facts([(0, true), (1, true), (2, false)])
        XCTAssertEqual(s.heuristicDistance(to: cond), 2)
    }

    func testHeuristicZeroWhenSatisfied() {
        let s = BooleanWorldState.facts([(0, true), (1, true)])
        let cond = BooleanWorldState.facts([(0, true)])
        XCTAssertEqual(s.heuristicDistance(to: cond), 0)
    }

    // MARK: - Invariant: bits & ~mask == 0

    func testRawConstructorClampsBitsToMask() {
        let s = BooleanWorldState(bits: 0xFF, mask: 0x0F)
        XCTAssertEqual(s.bits, 0x0F, "bits outside mask must be cleared on construction")
        XCTAssertEqual(s.mask, 0x0F)
    }

    func testRawConstructorPreventsPhantomBitSatisfaction() {
        // Without the invariant, a state with bits=0xFF, mask=0x0F could be
        // tricked into satisfying a condition asking for bit 4 = true, even
        // though bit 4 is semantically "don't care" in that state.
        let phantom = BooleanWorldState(bits: 0xFF, mask: 0x0F)
        let cond = BooleanWorldState.facts([(4, true)])
        XCTAssertFalse(phantom.satisfies(cond), "phantom bits must not satisfy real conditions")
    }

    // MARK: - Equality, hashing and printing, which the type writes out itself

    func testEqualBitsUnderDifferentMasksAreDifferentStates() {
        // Fact 1 unknown is not fact 1 false.
        let unknown = BooleanWorldState(bits: 0b01, mask: 0b01)
        let known = BooleanWorldState(bits: 0b01, mask: 0b11)
        XCTAssertEqual(unknown.bits, known.bits)
        XCTAssertNotEqual(unknown, known)
        XCTAssertEqual(Set([unknown, known]).count, 2)
        XCTAssertEqual([unknown: "unknown", known: "known"][known], "known")
    }

    func testEqualStatesHashAlikeHoweverTheyWereBuilt() {
        var built = BooleanWorldState()
        built.set(3, to: true)
        built.set(0, to: false)
        built.set(5, to: true)
        built.clear(5)
        let written = BooleanWorldState(bits: 0b1000, mask: 0b1001)
        XCTAssertEqual(built, written)
        XCTAssertEqual(built.hashValue, written.hashValue)
        XCTAssertEqual(Set([built, written]).count, 1)
    }

    func testStatesThatDifferInOneBitAreUnequal() {
        let base = BooleanWorldState(bits: 0b1010, mask: 0b1111)
        for bit in 0..<4 {
            let flipped = BooleanWorldState(bits: base.bits ^ (1 << UInt64(bit)), mask: base.mask)
            XCTAssertNotEqual(base, flipped)
        }
    }

    func testAStatePrintsUnderTheNamesItIsReadBy() {
        let state = BooleanWorldState(bits: 1, mask: 5)
        XCTAssertEqual(String(describing: state), "BooleanWorldState(bits: 1, mask: 5)")
        var dumped = ""
        dump(state, to: &dumped)
        XCTAssertTrue(dumped.contains("bits: 1"))
        XCTAssertFalse(dumped.contains("_"))
    }
}
