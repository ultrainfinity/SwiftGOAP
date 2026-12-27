import XCTest
@testable import SwiftGOAP

// Where a fact lives in a `RichWorldState` depends on its place in the
// schema: a boolean among the first 32 facts is tested in a half-word of the
// conditions, any fact among the first 64 has its plane bits in the state's
// own two words, the rest in its storage. `MixedFact`, which the differential
// tests draw their problems from, is 192 facts with every number and text
// beyond the 100th — so it never puts a number or a text in the state's own
// words, nor a schema that does not fill its last plane word. The schemas
// here do, and run the same comparison against the reference.

/// A fact type whose facts are numbers `0..<size`, a fact's number settling
/// its kind.
private protocol LaidOut: RichFact {
    init(number: Int)
    var number: Int { get }
    static var size: Int { get }
    static func kind(of number: Int) -> MixedProblem.Kind
}

extension LaidOut {
    var factIndex: Int { number }
    var kind: FactKind {
        switch Self.kind(of: number) {
        case .bool: return .bool
        case .number: return .number
        case .text: return .text
        }
    }

    static var allCases: [Self] { (0..<size).map(Self.init(number:)) }

    /// Under the names the reference uses.
    static func named<Value>(_ facts: [Self: Value]) -> [String: Value] {
        Dictionary(uniqueKeysWithValues: facts.map { (MixedProblem.key($0.key.number), $0.value) })
    }
}

/// 140 facts, the kinds interleaved: 40 booleans, then 60 numbers at places
/// 40..<100 — across the end of the state's own words — then 40 texts
/// across the end of the first plane in storage. The last plane word is not
/// full.
private struct Interleaved: LaidOut {
    let number: Int
    init(number: Int) { self.number = number }
    static let size = 140
    static func kind(of number: Int) -> MixedProblem.Kind {
        switch number % 7 {
        case 0, 1: return .bool
        case 2, 3, 4: return .number
        default: return .text
        }
    }
    static let schema = RichSchema<Interleaved>()
}

/// 135 facts, 130 of them boolean — in the half-word, the state's own
/// words and two planes of storage — and a few numbers and texts at the end.
private struct MostlyFlags: LaidOut {
    let number: Int
    init(number: Int) { self.number = number }
    static let size = 135
    static func kind(of number: Int) -> MixedProblem.Kind {
        switch number {
        case 7, 70, 134: return .number
        case 33, 99: return .text
        default: return .bool
        }
    }
    static let schema = RichSchema<MostlyFlags>()
}

/// 70 facts: 62 booleans, numbers on both sides of the 64th place, and
/// texts after them.
private struct JustOverAWord: LaidOut {
    let number: Int
    init(number: Int) { self.number = number }
    static let size = 70
    static func kind(of number: Int) -> MixedProblem.Kind {
        number < 62 ? .bool : number < 66 ? .number : .text
    }
    static let schema = RichSchema<JustOverAWord>()
}

/// 40 flags and nothing else: a state over it is its two words, with no
/// storage at all.
private struct FlagsAlone: LaidOut {
    let number: Int
    init(number: Int) { self.number = number }
    static let size = 40
    static func kind(of number: Int) -> MixedProblem.Kind { .bool }
    static let schema = RichSchema<FlagsAlone>()
}

/// Exactly 64 facts of every kind: the state's own words are full, and
/// nothing is left for a plane in storage.
private struct ExactlyAWord: LaidOut {
    let number: Int
    init(number: Int) { self.number = number }
    static let size = 64
    static func kind(of number: Int) -> MixedProblem.Kind {
        number % 4 == 3 ? .text : number % 4 == 2 ? .number : .bool
    }
    static let schema = RichSchema<ExactlyAWord>()
}

/// 65 facts: one text fact alone in a plane in storage.
private struct AWordAndOne: LaidOut {
    let number: Int
    init(number: Int) { self.number = number }
    static let size = 65
    static func kind(of number: Int) -> MixedProblem.Kind {
        number % 4 == 3 ? .text : number % 4 == 2 ? .number : .bool
    }
    static let schema = RichSchema<AWordAndOne>()
}

/// 35 booleans, so three of them are past the half-word, two numbers and
/// two texts.
private enum Board: Int, RichFact {
    case b0, b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, b11, b12, b13, b14, b15, b16, b17, b18, b19
    case b20, b21, b22, b23, b24, b25, b26, b27, b28, b29, b30, b31, b32, b33, b34
    case x, y, title, owner

    var kind: FactKind { rawValue < 35 ? .bool : rawValue < 37 ? .number : .text }
    static let schema = RichSchema<Board>()
}

/// A fact type that gets `schema` wrong: computed, so made on every use.
private enum Careless: Int, RichFact {
    case one, two

    var kind: FactKind { .bool }
    static var schema: RichSchema<Careless> { RichSchema() }
}

final class RichLayoutTests: XCTestCase {

    // MARK: - Against the reference, on every boundary of the layout

    func testNumbersAndTextAcrossTheEndsOfTheWordsAgree() {
        XCTAssertEqual(Interleaved.schema.place(of: Interleaved(number: 2)).dense, 40)
        compare(Interleaved.self, seed: 0x1A7E_0001)
    }

    func testFlagsInEveryPartOfTheLayoutAgree() {
        XCTAssertEqual(MostlyFlags.allCases.filter { $0.kind == .bool }.count, 130)
        compare(MostlyFlags.self, seed: 0x1A7E_0002)
    }

    func testASchemaJustOverAWordAgrees() {
        compare(JustOverAWord.self, seed: 0x1A7E_0003)
    }

    func testSchemasThatFillTheStatesOwnWordsAgree() {
        XCTAssertNil(RichWorldState<FlagsAlone>().storage.buffer, "flags alone need no storage")
        compare(FlagsAlone.self, seed: 0x1A7E_0004, rounds: 150)
        compare(ExactlyAWord.self, seed: 0x1A7E_0005, rounds: 150)
        XCTAssertEqual(AWordAndOne.schema.place(of: AWordAndOne(number: 63)).dense, 64)
        compare(AWordAndOne.self, seed: 0x1A7E_0006, rounds: 150)
    }

    /// Walks a few states over `Fact` on both implementations, asking the
    /// same of each: what holds, how far, what the effects leave, what they
    /// pin, which states are equal. Half the facts drawn sit on a boundary
    /// of the layout.
    private func compare<Fact: LaidOut>(
        _: Fact.Type, seed: UInt64, rounds: Int = 300, file: StaticString = #filePath, line: UInt = #line
    ) {
        var generator = PropertyBasedTests.SplitMix64(state: seed)
        let schema = Fact.schema
        let edges: Set<Int> = [0, 1, 30, 31, 32, 33, 62, 63, 64, 65, 126, 127, 128, 129]
        let onAnEdge = Fact.allCases.filter { edges.contains(schema.place(of: $0).dense) }
        var asked = 0

        func check<Value: Equatable>(_ library: Value, _ reference: Value, _ what: @autoclosure () -> String) {
            XCTAssertEqual(library, reference, what(), file: file, line: line)
        }

        for round in 0..<rounds {
            var facts: [Fact] = []
            while facts.count < 8 {
                let fact = Bool.random(using: &generator)
                    ? onAnEdge[Int.random(in: 0..<onAnEdge.count, using: &generator)]
                    : Fact(number: Int.random(in: 0..<Fact.size, using: &generator))
                if !facts.contains(fact) { facts.append(fact) }
            }
            func kind(_ fact: Fact) -> MixedProblem.Kind { Fact.kind(of: fact.number) }

            var start: [Fact: StateValue] = [:]
            for fact in facts where Int.random(in: 0..<5, using: &generator) > 0 {
                start[fact] = MixedProblem.value(of: kind(fact), &generator)
            }
            var libraryStates = [RichWorldState<Fact>(start)]
            var referenceStates = [ReferenceRichWorldState(Fact.named(start))]
            check(exact(Fact.named(libraryStates[0].values)), exact(referenceStates[0].values), "start, round \(round)")

            for step in 0..<6 {
                let at = "round \(round), step \(step)"

                // Conditions: built in two orders, read back, and asked of
                // every state so far.
                var conditions: [Fact: StateCondition] = [:]
                for fact in facts.shuffled(using: &generator).prefix(Int.random(in: 1...6, using: &generator)) {
                    conditions[fact] = MixedProblem.condition(on: kind(fact), &generator)
                }
                let compiled = RichConditions(conditions)
                var again = RichConditions<Fact>.Builder()
                for (fact, condition) in conditions.shuffled(using: &generator) { again.add(condition, on: fact) }
                check(compiled, again.finished(), "conditions in another order, \(at)")
                check(compiled.hashValue, again.finished().hashValue, "their hash, \(at)")
                check(compiled.count, conditions.count, "their count, \(at)")
                check(
                    exact(Fact.named(compiled.conditions)),
                    exact(Fact.named(conditions.mapValues { condition -> StateCondition in
                        // "Not true" is stored as the "false" it means.
                        if case .notEquals(.bool(let flag)) = condition { return .equals(.bool(!flag)) }
                        return condition
                    })),
                    "conditions read back, \(at)"
                )
                for (library, reference) in zip(libraryStates, referenceStates) {
                    check(library.satisfies(compiled), reference.satisfies(Fact.named(conditions)), "satisfies \(conditions), \(at)")
                    check(
                        library.heuristicDistance(to: compiled), reference.heuristicDistance(to: Fact.named(conditions)),
                        "distance to \(conditions), \(at)"
                    )
                    asked += 1
                }

                // Effects: a number that is known may be added to.
                let current = referenceStates[referenceStates.count - 1]
                var effects: [Fact: StateEffect] = [:]
                for fact in facts.shuffled(using: &generator).prefix(Int.random(in: 1...5, using: &generator)) {
                    let known = current.values[MixedProblem.key(fact.number)] != nil
                    effects[fact] = MixedProblem.effect(on: kind(fact), additive: known, &generator)
                }
                let applied = RichEffects(effects)
                var appliedAgain = RichEffects<Fact>.Builder()
                for (fact, effect) in effects.shuffled(using: &generator) { appliedAgain.add(effect, on: fact) }
                check(applied, appliedAgain.finished(), "effects in another order, \(at)")
                check(applied.hashValue, appliedAgain.finished().hashValue, "their hash, \(at)")
                check(applied.count, effects.count, "their count, \(at)")

                let library = libraryStates[libraryStates.count - 1].applying(applied)
                let reference = current.applying(Fact.named(effects))
                check(exact(Fact.named(library.values)), exact(reference.values), "applying \(effects), \(at)")
                // Reached by effects, and written out: one state, one hash.
                let written = RichWorldState<Fact>(library.values)
                check(library, written, "the state written out, \(at)")
                check(library.hashValue, written.hashValue, "its hash, \(at)")

                // Pinned conditions: what the reference pins, and equal to
                // the same conditions written by hand.
                let pinned = library.conditions(pinning: applied)
                check(
                    exact(Fact.named(pinned.conditions)), exact(reference.conditions(pinning: Fact.named(effects))),
                    "pinning \(effects), \(at)"
                )
                XCTAssertTrue(library.satisfies(pinned), "pinned conditions hold, \(at)", file: file, line: line)
                check(pinned, RichConditions(pinned.conditions), "pinned conditions written out, \(at)")
                check(pinned.hashValue, RichConditions(pinned.conditions).hashValue, "their hash, \(at)")

                libraryStates.append(library)
                referenceStates.append(reference)
            }

            for one in libraryStates.indices {
                for other in libraryStates.indices {
                    let same = referenceStates[one] == referenceStates[other]
                    check(libraryStates[one] == libraryStates[other], same, "states \(one) and \(other), round \(round)")
                    if same {
                        check(libraryStates[one].hashValue, libraryStates[other].hashValue, "their hashes, round \(round)")
                    }
                }
            }

            // Forgetting facts leaves the state the others make up.
            let last = libraryStates[libraryStates.count - 1]
            var forgetful = last
            var remembered = referenceStates[referenceStates.count - 1].values
            for fact in facts.prefix(3) {
                forgetful[fact] = nil
                remembered[MixedProblem.key(fact.number)] = nil
            }
            check(exact(Fact.named(forgetful.values)), exact(remembered), "forgetting, round \(round)")
            check(forgetful, RichWorldState(forgetful.values), "the state after forgetting, round \(round)")
            check(forgetful.hashValue, RichWorldState(forgetful.values).hashValue, "its hash, round \(round)")
            check(
                exact(Fact.named(last.values)), exact(referenceStates[referenceStates.count - 1].values),
                "the state it was copied from, round \(round)"
            )
        }
        XCTAssertGreaterThan(asked, rounds * 6, file: file, line: line)
    }

    // MARK: - Part of a state

    func testKeepingSomeFactsIsTheStateOfThoseFactsOnEveryLayout() {
        keep(Interleaved.self, seed: 0x4EE9_0001)
        keep(MostlyFlags.self, seed: 0x4EE9_0002)
        keep(JustOverAWord.self, seed: 0x4EE9_0003)
        keep(FlagsAlone.self, seed: 0x4EE9_0004)
        keep(ExactlyAWord.self, seed: 0x4EE9_0005)
        keep(AWordAndOne.self, seed: 0x4EE9_0006)
    }

    /// `keeping`, which the sub-plan cache makes its keys with, against the
    /// same state written out with the other facts left off.
    private func keep<Fact: LaidOut>(_: Fact.Type, seed: UInt64, file: StaticString = #filePath, line: UInt = #line) {
        var generator = PropertyBasedTests.SplitMix64(state: seed)
        for round in 0..<300 {
            var values: [Fact: StateValue] = [:]
            var known: [Fact] = []
            for _ in 0..<Int.random(in: 0...24, using: &generator) {
                let fact = Fact(number: Int.random(in: 0..<Fact.size, using: &generator))
                if values[fact] == nil { known.append(fact) }
                values[fact] = MixedProblem.value(of: Fact.kind(of: fact.number), &generator)
            }
            // About half of what the state knows, and a few facts it may not.
            var chosen: Set<Fact> = []
            for fact in known where Bool.random(using: &generator) { chosen.insert(fact) }
            for _ in 0..<4 { chosen.insert(Fact(number: Int.random(in: 0..<Fact.size, using: &generator))) }

            let state = RichWorldState(values)
            let kept = state.keeping(RichSelection(chosen))
            let written = RichWorldState(values.filter { chosen.contains($0.key) })
            XCTAssertEqual(kept, written, "round \(round)", file: file, line: line)
            XCTAssertEqual(kept.hashValue, written.hashValue, "round \(round)", file: file, line: line)
            XCTAssertEqual(
                exact(Fact.named(kept.values)), exact(Fact.named(values.filter { chosen.contains($0.key) })),
                "round \(round)", file: file, line: line
            )
            XCTAssertEqual(state, RichWorldState(values), "the state it was taken from, round \(round)", file: file, line: line)
            // Keeping everything, and keeping again, change nothing.
            XCTAssertEqual(state.keeping(RichSelection(Set(Fact.allCases))), state, file: file, line: line)
            XCTAssertEqual(kept.keeping(RichSelection(chosen)), kept, file: file, line: line)
        }
    }

    // MARK: - Values

    func testAnIntegerWrittenOverARealIsAnInteger() {
        var state: RichWorldState<Board> = [.x: 2.5]
        state[.x] = 5
        XCTAssertEqual(state[.x], .integer(5))
        XCTAssertEqual(state, [.x: 5])
        XCTAssertEqual(state.hashValue, RichWorldState<Board>([.x: 5]).hashValue)
        XCTAssertEqual(RichWorldState<Board>([.x: 2.5]).applying([.x: 5]), [.x: 5])
    }

    func testANaNReachedByAddingIsTheNaNAStateHolds() {
        let state: RichWorldState<Board> = [.x: 1.0]
        // A NaN with its sign set: whatever the sum's bits, one NaN is kept.
        let reached = state.applying([.x: .add(-Double.nan)])
        XCTAssertEqual(reached, [.x: .real(.nan)])
        XCTAssertEqual(reached.hashValue, RichWorldState<Board>([.x: .real(.nan)]).hashValue)
        XCTAssertEqual(RichWorldState<Board>([.x: 1]).applying([.x: .add(-Double.nan)]), [.x: .real(.nan)])
        // Infinity less infinity is a NaN the processor makes, with the sign
        // it gives it: set on x86, clear on ARM.
        let lost = RichWorldState<Board>([.x: .real(.infinity)]).applying([.x: .subtract(.infinity)])
        XCTAssertEqual(lost, [.x: .real(.nan)])
        XCTAssertEqual(lost.hashValue, RichWorldState<Board>([.x: .real(.nan)]).hashValue)
    }

    func testStatesThatDifferInANumberOrATextHashApart() {
        // A hash that left the storage out would still agree with `==`, and
        // put every one of these states in the same bucket.
        let numbers = Set((0..<200).map { RichWorldState<Board>([.x: .integer($0), .b3: true]).hashValue })
        XCTAssertGreaterThan(numbers.count, 190)
        let reached = Set((0..<200).map {
            RichWorldState<Board>([.x: 0, .y: 0]).applying([.x: .add(Double($0)), .y: .set(.integer($0 / 2))]).hashValue
        })
        XCTAssertGreaterThan(reached.count, 190)
        let texts = Set((0..<200).map { RichWorldState<Board>([.title: .text("chapter \($0)")]).hashValue })
        XCTAssertGreaterThan(texts.count, 190)
    }

    func testTellingAStateWhatItHoldsLeavesItSharingItsStorage() {
        let state: RichWorldState<Board> = [.x: 4, .title: "Ada", .b3: true]
        var told = state
        told[.x] = 4
        told[.title] = "Ada"
        told[.owner] = nil
        told[.y] = nil
        XCTAssertTrue(told.storage.buffer === state.storage.buffer)
        XCTAssertTrue(state.applying([.title: "Ada", .x: 4, .b3: false]).storage.buffer === state.storage.buffer)
        XCTAssertFalse(state.applying([.title: "Bob"]).storage.buffer === state.storage.buffer)
        XCTAssertEqual(state.applying([.title: "Bob"]).text(.title), "Bob")
        XCTAssertEqual(state.text(.title), "Ada")
        // A state with nothing known shares the schema's, and leaves it empty.
        var first = RichWorldState<Board>()
        XCTAssertTrue(first.storage.buffer === Board.schema.emptyStorage.buffer)
        first[.x] = 1
        first[.title] = "x"
        XCTAssertEqual(first.values, [.x: 1, .title: "x"])
        XCTAssertEqual(RichWorldState<Board>().values, [:])
        XCTAssertEqual(RichWorldState<Board>().hashValue, RichWorldState<Board>([:]).hashValue)
    }

    // MARK: - Conditions and effects past the half-word

    func testConditionsOverFlagsPastTheHalfWordAreEqualInAnyOrder() {
        let one: RichConditions<Board> = [.b32: true, .title: "a", .b33: false, .owner: "b", .b34: true, .b2: true]
        let other: RichConditions<Board> = [.owner: "b", .b34: true, .b2: true, .title: "a", .b33: false, .b32: true]
        XCTAssertEqual(one, other)
        XCTAssertEqual(one.hashValue, other.hashValue)
        XCTAssertEqual(one.count, 6)
        XCTAssertEqual(one.conditions, [
            .b32: .equals(true), .title: .equals("a"), .b33: .equals(false), .owner: .equals("b"),
            .b34: .equals(true), .b2: .equals(true),
        ])
        XCTAssertNotEqual(one, [.b32: true, .title: "b", .b33: false, .owner: "a", .b34: true, .b2: true])
        XCTAssertNotEqual(one, [.b32: true, .title: "a", .b33: true, .owner: "b", .b34: true, .b2: true])

        let state: RichWorldState<Board> = [.b32: true, .b33: false, .b34: true, .b2: true, .title: "a", .owner: "b"]
        XCTAssertTrue(state.satisfies(one))
        XCTAssertEqual(state.applying([.b33: true, .owner: "c"]).heuristicDistance(to: one), 2)
        XCTAssertEqual(RichWorldState<Board>().heuristicDistance(to: one), 6)
    }

    func testEffectsOverFlagsPastTheHalfWordAreEqualInAnyOrder() {
        let one: RichEffects<Board> = [.b32: true, .title: "a", .b33: false, .owner: "b", .b2: true]
        let other: RichEffects<Board> = [.owner: "b", .b2: true, .b33: false, .title: "a", .b32: true]
        XCTAssertEqual(one, other)
        XCTAssertEqual(one.hashValue, other.hashValue)
        XCTAssertEqual(one.count, 5)
        XCTAssertEqual(one.effects, [
            .b32: .set(true), .title: .set("a"), .b33: .set(false), .owner: .set("b"), .b2: .set(true),
        ])
        XCTAssertNotEqual(one, [.b32: true, .title: "b", .b33: false, .owner: "a", .b2: true])
        XCTAssertEqual(
            RichWorldState<Board>().applying(one).values,
            [.b32: true, .title: "a", .b33: false, .owner: "b", .b2: true]
        )
    }

    func testPinnedConditionsAreTheSameConditionsWrittenOut() {
        let effects: RichEffects<Board> = [
            .b3: true, .b31: false, .b32: true, .b33: false, .x: .add(1), .title: "a", .owner: "b",
        ]
        // Facts the effects do not name, true and false, on both sides of
        // the half-word: none of them may leak into what is pinned.
        let state = RichWorldState<Board>([.x: 0, .b5: true, .b6: false, .b34: true, .y: 2]).applying(effects)
        let pinned = state.conditions(pinning: effects)
        XCTAssertEqual(pinned.conditions, [
            .b3: .equals(true), .b31: .equals(false), .b32: .equals(true), .b33: .equals(false),
            .x: .greaterThanOrEqual(1), .title: .equals("a"), .owner: .equals("b"),
        ])
        XCTAssertEqual(pinned, RichConditions(pinned.conditions))
        XCTAssertEqual(pinned.hashValue, RichConditions(pinned.conditions).hashValue)
        XCTAssertEqual(pinned.count, 7)
    }

    func testNotTrueIsFalseAndAddingNegativeZeroIsAddingZero() {
        // An unknown flag fails both, so the two conditions are one.
        XCTAssertEqual(RichConditions<Board>([.b0: .notEquals(true), .b33: .notEquals(false)]), [.b0: false, .b33: true])
        XCTAssertEqual(RichEffects<Board>([.x: .add(-0.0)]), [.x: .add(0.0)])
        XCTAssertEqual(RichEffects<Board>([.x: .subtract(0.0)]), [.x: .subtract(-0.0)])
        XCTAssertNotEqual(RichEffects<Board>([.x: .subtract(0.0)]), [.x: .add(0.0)])
        for effects: RichEffects<Board> in [[.x: .add(-0.0)], [.x: .subtract(0.0)], [.x: .subtract(-0.0)]] {
            switch effects.effects[.x] {
            case .add(let amount)?, .subtract(let amount)?:
                XCTAssertEqual(amount.sign, .plus, "\(effects)")
            default:
                XCTFail("\(effects)")
            }
        }
        XCTAssertEqual(RichWorldState<Board>([.x: 3]).applying([.x: .add(-0.0)]), [.x: 3])
        XCTAssertEqual(RichWorldState<Board>([.x: 0.0]).applying([.x: .subtract(0.0)]), [.x: 0.0])
    }

    // MARK: - The schema

    func testASchemaMadeOnEveryUseIsTold() {
        XCTAssertTrue(RichSchema<Board>.isMadeOnce)
        XCTAssertTrue(RichSchema<Interleaved>.isMadeOnce)
        XCTAssertFalse(RichSchema<Careless>.isMadeOnce)
        XCTAssertTrue(RichSchema<Careless>.madeAgainMessage.contains("static let schema = RichSchema<Careless>()"))
        // It is slower, not wrong.
        XCTAssertEqual(RichWorldState<Careless>([.one: true]).bool(.one), true)
    }
}

// MARK: - A state with storage of its own

extension RichLayoutTests {
    func testAnUnsharedStateIsTheSameStateInStorageOfItsOwn() {
        let state: RichWorldState<Board> = [.x: 4, .y: 2.5, .title: "Ada", .owner: "Grace", .b3: true, .b34: false]
        let own = state.unshared()
        XCTAssertEqual(own, state)
        XCTAssertEqual(own.hashValue, state.hashValue)
        XCTAssertEqual(own.searchHash, state.searchHash)
        XCTAssertEqual(own.values, state.values)
        XCTAssertNotNil(own.storage.buffer)
        XCTAssertFalse(own.storage.buffer === state.storage.buffer)
        // Asked again, it is another again: nothing says a state is unshared already.
        XCTAssertFalse(own.unshared().storage.buffer === own.storage.buffer)
        // A plain copy still shares.
        let copy = state
        XCTAssertTrue(copy.storage.buffer === state.storage.buffer)
    }

    func testWhatComesOfAnUnsharedStateSharesWithItAndNotWithTheOriginal() {
        let state: RichWorldState<Board> = [.x: 4, .title: "Ada", .b3: true]
        let own = state.unshared()
        // Flags alone change nothing in the storage, so the successor keeps its parent's.
        let flagged = own.applying([.b3: false, .b7: true])
        XCTAssertTrue(flagged.storage.buffer === own.storage.buffer)
        XCTAssertFalse(flagged.storage.buffer === state.storage.buffer)
        XCTAssertEqual(flagged, state.applying([.b3: false, .b7: true]))
        // A number written is storage of the successor's own, as ever, and neither parent changes.
        let moved = own.applying([.x: .add(1), .title: "Bob"])
        XCTAssertFalse(moved.storage.buffer === own.storage.buffer)
        XCTAssertEqual(moved, state.applying([.x: .add(1), .title: "Bob"]))
        XCTAssertEqual(own, state)
        XCTAssertEqual(state.values, [.x: 4, .title: "Ada", .b3: true])
    }

    func testWritingToAnUnsharedStateLeavesTheOriginalAlone() {
        let state: RichWorldState<Board> = [.x: 4, .title: "Ada"]
        var own = state.unshared()
        own[.x] = 9
        own[.title] = "Bob"
        own[.owner] = "Grace"
        XCTAssertEqual(state.values, [.x: 4, .title: "Ada"])
        XCTAssertEqual(own.values, [.x: 9, .title: "Bob", .owner: "Grace"])
        var original = state
        original[.title] = "Eve"
        XCTAssertEqual(state.unshared().text(.title), "Ada")
        XCTAssertEqual(original.text(.title), "Eve")
    }

    func testAStateWithNoStorageIsItselfUnshared() {
        let flags: RichWorldState<FlagsAlone> = RichWorldState<FlagsAlone>()
        XCTAssertNil(flags.unshared().storage.buffer)
        XCTAssertEqual(flags.unshared(), flags)
        // And a state with nothing known leaves the schema's empty storage as it was.
        let nothing = RichWorldState<Board>().unshared()
        XCTAssertFalse(nothing.storage.buffer === Board.schema.emptyStorage.buffer)
        XCTAssertEqual(nothing, RichWorldState<Board>())
        XCTAssertEqual(RichWorldState<Board>().values, [:])
    }

    func testAStateThatRefersToNothingIsUnsharedAsItIs() {
        let flat = BooleanWorldState(bits: 0b1011, mask: 0b1111)
        XCTAssertEqual(flat.unshared(), flat)
    }

    func testAPlanFromAnUnsharedStateIsThePlanFromTheState() {
        let actions: [BasicAction<RichWorldState<Board>>] = [
            BasicAction(name: "step", cost: 1, preconditions: [.x: .lessThan(3)], effects: [.x: .add(1)]),
            BasicAction(name: "tidy", cost: 1, preconditions: [.b0: false], effects: [.b0: true]),
            BasicAction(name: "sign", cost: 2, preconditions: [.x: .atLeast(3), .b0: true], effects: [.title: "done"]),
        ]
        let start: RichWorldState<Board> = [.x: 0, .b0: false, .title: "draft"]
        let goal: RichConditions<Board> = [.title: "done"]
        let planner = GOAPPlanner<RichWorldState<Board>>()
        let shared = planner.search(from: start, goal: goal, actions: actions)
        let own = planner.search(from: start.unshared(), goal: goal, actions: actions)
        XCTAssertEqual(own.plan?.actions.map(\.name), shared.plan?.actions.map(\.name))
        XCTAssertEqual(own.plan?.states, shared.plan?.states)
        XCTAssertEqual(own.statistics, shared.statistics)
        XCTAssertEqual(own.plan?.actions.count, 5)
        // Nothing the search from the unshared state reached refers to the start's storage.
        XCTAssertEqual(own.plan?.states.contains { $0.storage.buffer === start.storage.buffer }, false)
        XCTAssertEqual(shared.plan?.states.contains { $0.storage.buffer === start.storage.buffer }, true)
    }
}

extension RichLayoutTests {
    /// Where the characters of a string too long for its own two words are kept.
    private func characters(of string: String) -> UnsafeRawPointer? {
        string.utf8.withContiguousStorageIfAvailable { UnsafeRawPointer($0.baseAddress) } ?? nil
    }

    private func list(of state: RichWorldState<Board>) -> UnsafeRawPointer? {
        state.storage.texts.withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) }
    }

    func testAnUnsharedStateHasAListOfStringsAndStringsOfItsOwn() {
        // Made at run time, and longer than a string keeps in its own words.
        let long = String(repeating: "a trader of some standing; ", count: 2)
        let state: RichWorldState<Board> = [.x: 4, .title: .text(long), .owner: "Ada"]
        let copy = state
        XCTAssertEqual(list(of: copy), list(of: state), "a copy shares the list")
        XCTAssertEqual(characters(of: copy.text(.title) ?? ""), characters(of: state.text(.title) ?? ""))

        let own = state.unshared()
        XCTAssertEqual(own.text(.title), long)
        XCTAssertEqual(own.text(.owner), "Ada")
        XCTAssertNotNil(list(of: own))
        XCTAssertNotEqual(list(of: own), list(of: state))
        XCTAssertNotNil(characters(of: own.text(.title) ?? ""))
        XCTAssertNotEqual(characters(of: own.text(.title) ?? ""), characters(of: state.text(.title) ?? ""))
        XCTAssertEqual(own, state)
        XCTAssertEqual(own.searchHash, state.searchHash)

        // States built apart share the schema's list until a text is written; unshared, they do not.
        let first: RichWorldState<Board> = [.x: 1]
        let second: RichWorldState<Board> = [.y: 2]
        XCTAssertEqual(list(of: first), list(of: second))
        XCTAssertNotEqual(list(of: first.unshared()), list(of: first))
        XCTAssertEqual(first.unshared(), first)
    }

    func testAStateOfMoreFactsThanAWordHoldsIsUnsharedWhole() {
        var state = RichWorldState<Interleaved>()
        for number in 0..<Interleaved.size where number % 5 != 4 {
            let fact = Interleaved(number: number)
            switch Interleaved.kind(of: number) {
            case .bool: state[fact] = .bool(number % 3 == 0)
            case .number:
                state[fact] = number % 2 == 0 ? .integer(number * 7 - 300) : .real(number == 45 ? .nan : Double(number) / 8)
            case .text: state[fact] = .text(String(repeating: "fact \(number), ", count: 1 + number % 4))
            }
        }
        let own = state.unshared()
        XCTAssertEqual(own, state)
        XCTAssertEqual(own.hashValue, state.hashValue)
        XCTAssertEqual(own.searchHash, state.searchHash)
        XCTAssertEqual(own.storage.hash, state.storage.hash)
        XCTAssertEqual(own.storage.count, state.storage.count)
        XCTAssertEqual(own.storage.texts, state.storage.texts)
        XCTAssertFalse(own.storage.buffer === state.storage.buffer)
        for number in 0..<Interleaved.size {
            let fact = Interleaved(number: number)
            if number == 45 {
                XCTAssertEqual(own.number(fact)?.isNaN, true)
            } else {
                XCTAssertEqual(own[fact], state[fact], "fact \(number)")
            }
        }
        // And goes on as the state does.
        let effects: RichEffects<Interleaved> = [
            Interleaved(number: 0): .set(.bool(false)), Interleaved(number: 100): .set(.integer(5)),
            Interleaved(number: 139): .set(.text("the last")),
        ]
        XCTAssertEqual(own.applying(effects), state.applying(effects))
        XCTAssertEqual(own.applying(effects).searchHash, state.applying(effects).searchHash)
    }
}
