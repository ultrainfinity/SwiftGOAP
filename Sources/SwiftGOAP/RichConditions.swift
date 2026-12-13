// Conditions and effects of a `RichWorldState`, compiled.
//
// An action is written with a dictionary of conditions and a dictionary of
// effects, and is then tried against thousands of states. Looking a fact up
// by key for each of them is most of what the dictionary-backed state spent
// its time on, so the looking-up is done once, here, when the conditions or
// effects are made: every fact is resolved to where it lives in a state, and
// what is kept is that place and what to do there.
//
// Boolean facts among a schema's first 32 are not even a list: they are two
// half-words, tested or applied in one step, as in `BooleanWorldState`.
// Everything else is a short flat list of plain records, held behind one
// reference that is `nil` when there is nothing in it — so that conditions
// and effects on those boolean facts alone are copied as plain words, with
// nothing to count. An action is copied whenever the search records the step
// it took.
//
// Thirty-two, and not the sixty-four a state keeps in line, because of what
// it does to the size of an action. Two words and a reference are 24 bytes;
// two of those, a name and a cost make a `BasicAction` of 72. Two half-words
// and a reference are 16 bytes, and the action is 56, the size it is over a
// `BooleanWorldState`. The difference was measured: with the wider action an
// agent's update took a little over twice as long (108 ns to 235 ns) and
// following a plan an eighth longer, while searching cost the same.

// MARK: - One test, one change

/// One condition on a fact outside the two words of `RichConditions`: a
/// numeric or text fact, or a word's worth of boolean facts beyond the 64th.
@usableFromInline
struct RichTest: Hashable, Sendable {
    @usableFromInline
    enum Code: UInt8, Sendable {
        /// Boolean facts sharing one plane word: `bit` is which of them are
        /// tested, `operand` what they have to be.
        case flags
        case equalsInteger, notEqualsInteger
        case equalsReal, notEqualsReal
        case greaterThan, greaterThanOrEqual, lessThan, lessThanOrEqual
        case textEquals, textNotEquals
    }

    @usableFromInline let code: Code
    /// The fact's dense index; for `.flags`, that of the word's first bit.
    @usableFromInline let dense: Int32
    /// As `RichSchema.Place.plane`.
    @usableFromInline let plane: Int32
    /// As `RichSchema.Place.slot`.
    @usableFromInline let slot: Int32
    /// Index among the state's strings, for a text fact.
    @usableFromInline let text: Int32
    /// Index among the conditions' own strings, for a text fact.
    @usableFromInline let string: Int32
    @usableFromInline let bit: UInt64
    /// An integer's bits, a real's canonical bits, or a text's fingerprint.
    @usableFromInline let operand: UInt64

    @inlinable
    init(code: Code, dense: Int, plane: Int, slot: Int, text: Int, string: Int, bit: UInt64, operand: UInt64) {
        self.code = code
        self.dense = Int32(truncatingIfNeeded: dense)
        self.plane = Int32(truncatingIfNeeded: plane)
        self.slot = Int32(truncatingIfNeeded: slot)
        self.text = Int32(truncatingIfNeeded: text)
        self.string = Int32(truncatingIfNeeded: string)
        self.bit = bit
        self.operand = operand
    }
}

/// One effect on a fact outside the two words of `RichEffects`.
@usableFromInline
struct RichOp: Hashable, Sendable {
    @usableFromInline
    enum Code: UInt8, Sendable {
        /// Boolean facts sharing one plane word: `bit` is which of them are
        /// set, `operand` what to.
        case flags
        case setInteger, setReal
        /// Add `operand`, a real's bits, to a number; `whole` is the same
        /// amount as an integer where it is one.
        case add
        case setText
    }

    @usableFromInline let code: Code
    @usableFromInline let dense: Int32
    @usableFromInline let plane: Int32
    @usableFromInline let slot: Int32
    @usableFromInline let text: Int32
    @usableFromInline let string: Int32
    @usableFromInline let bit: UInt64
    @usableFromInline let operand: UInt64
    @usableFromInline let whole: Int
    /// Whether `whole` holds the amount.
    @usableFromInline let isWhole: Bool
    /// Whether a goal pinned on this effect asks for at least what was
    /// reached (and not at most).
    @usableFromInline let pinsUpward: Bool
    /// Whether the effect was written as a subtraction; `operand` holds
    /// what is added either way.
    @usableFromInline let isSubtraction: Bool

    @inlinable
    init(
        code: Code, dense: Int, plane: Int, slot: Int, text: Int, string: Int, bit: UInt64, operand: UInt64,
        whole: Int = 0, isWhole: Bool = false, pinsUpward: Bool = false, isSubtraction: Bool = false
    ) {
        self.code = code
        self.dense = Int32(truncatingIfNeeded: dense)
        self.plane = Int32(truncatingIfNeeded: plane)
        self.slot = Int32(truncatingIfNeeded: slot)
        self.text = Int32(truncatingIfNeeded: text)
        self.string = Int32(truncatingIfNeeded: string)
        self.bit = bit
        self.operand = operand
        self.whole = whole
        self.isWhole = isWhole
        self.pinsUpward = pinsUpward
        self.isSubtraction = isSubtraction
    }
}

// MARK: - Conditions

/// What a `RichWorldState` has to be for an action to apply, or for a goal
/// to hold: a condition for each of some facts.
///
/// Written as a dictionary literal from fact to `StateCondition`. A bare
/// value stands for "equals it":
///
/// ```swift
/// let needs: RichConditions<Ship> = [.docked: true, .credits: .atLeast(100)]
/// ```
///
/// A condition that cannot be asked of a fact of its kind — a threshold on a
/// boolean fact, a string compared with a number — stops the program here,
/// where the conditions are made, and not later in the middle of a search.
/// A boolean fact may be tested with `.equals` and `.notEquals` of a bool; a
/// numeric fact with any condition whose operand is a number; a text fact
/// with `.equals` and `.notEquals` of a string.
///
/// Conditions are made whole and not changed afterwards. To change some,
/// read them back, change the dictionary and make them again:
///
/// ```swift
/// var written = needs.conditions
/// written[.credits] = .atLeast(250)
/// let dearer = RichConditions(written)
/// ```
///
/// Two lists are equal when they ask the same of the same facts, in whatever
/// order they were written. For a boolean fact `.notEquals(true)` asks what
/// `.equals(false)` does — an unknown fact fails both — so the two are
/// equal, and read back as `.equals(false)`.
public struct RichConditions<Fact: RichFact>: Hashable, Sendable {
    /// Which boolean facts among the schema's first 32 are tested.
    @usableFromInline let care0: UInt32
    /// What they have to be.
    @usableFromInline let bits0: UInt32
    /// Everything else; `nil` when there is nothing else.
    @usableFromInline let more: More?

    /// The conditions that are not the two half-words: tests by dense index, and
    /// the strings of the text tests among them.
    @usableFromInline
    final class More: Sendable {
        @usableFromInline let tests: [RichTest]
        @usableFromInline let strings: [String]

        @inlinable
        init(tests: [RichTest], strings: [String]) {
            self.tests = tests
            self.strings = strings
        }
    }

    /// No conditions: every state satisfies them.
    @inlinable
    public init() {
        care0 = 0
        bits0 = 0
        more = nil
    }

    @inlinable
    init(care0: UInt32, bits0: UInt32, tests: [RichTest], strings: [String]) {
        self.care0 = care0
        self.bits0 = bits0
        self.more = tests.isEmpty ? nil : More(tests: tests, strings: strings)
    }

    /// The conditions in `conditions`.
    @inlinable
    public init(_ conditions: [Fact: StateCondition]) {
        var builder = Builder()
        for (fact, condition) in conditions { builder.add(condition, on: fact) }
        self = builder.finished()
    }

    @inlinable
    public static func == (lhs: RichConditions, rhs: RichConditions) -> Bool {
        guard lhs.care0 == rhs.care0, lhs.bits0 == rhs.bits0 else { return false }
        if lhs.more === rhs.more { return true }
        guard let left = lhs.more, let right = rhs.more else { return false }
        return left.tests == right.tests && left.strings == right.strings
    }

    @inlinable
    public func hash(into hasher: inout Hasher) {
        hasher.combine(care0)
        hasher.combine(bits0)
        hasher.combine(more?.tests)
    }

    /// Whether there are no conditions.
    @inlinable public var isEmpty: Bool { care0 == 0 && more == nil }

    /// How many facts are tested.
    public var count: Int {
        var total = care0.nonzeroBitCount
        for test in more?.tests ?? [] { total += test.code == .flags ? test.bit.nonzeroBitCount : 1 }
        return total
    }

    // MARK: Compiling

    /// Conditions being put together, one fact at a time.
    @usableFromInline
    struct Builder {
        @usableFromInline var care0: UInt32 = 0
        @usableFromInline var bits0: UInt32 = 0
        @usableFromInline var tests: [RichTest] = []
        @usableFromInline var strings: [String] = []

        @inlinable
        init() { assert(RichSchema<Fact>.isMadeOnce, RichSchema<Fact>.madeAgainMessage) }

        @inlinable
        mutating func add(_ condition: StateCondition, on fact: Fact) {
            let place = Fact.schema.place(of: fact)
            switch place.kind {
            case .bool:
                let required: Bool
                switch condition {
                case .equals(.bool(let value)): required = value
                // An unknown fact fails either way, so "not true" is "false".
                case .notEquals(.bool(let value)): required = !value
                default: RichConditions.mismatch(fact, place.kind, condition)
                }
                if place.dense < 32 {
                    let bit = UInt32(truncatingIfNeeded: place.bit)
                    precondition(care0 & bit == 0, "RichConditions: \(fact) is given twice")
                    care0 |= bit
                    if required { bits0 |= bit }
                } else {
                    addFlag(place, required, fact)
                }
            case .number:
                let code: RichTest.Code
                let operand: UInt64
                switch condition {
                case .equals(.integer(let value)): (code, operand) = (.equalsInteger, UInt64(bitPattern: Int64(value)))
                case .notEquals(.integer(let value)): (code, operand) = (.notEqualsInteger, UInt64(bitPattern: Int64(value)))
                case .equals(.real(let value)): (code, operand) = (.equalsReal, StateValue.canonical(value))
                case .notEquals(.real(let value)): (code, operand) = (.notEqualsReal, StateValue.canonical(value))
                case .greaterThan(let threshold): (code, operand) = (.greaterThan, StateValue.canonical(threshold))
                case .greaterThanOrEqual(let threshold): (code, operand) = (.greaterThanOrEqual, StateValue.canonical(threshold))
                case .lessThan(let threshold): (code, operand) = (.lessThan, StateValue.canonical(threshold))
                case .lessThanOrEqual(let threshold): (code, operand) = (.lessThanOrEqual, StateValue.canonical(threshold))
                default: RichConditions.mismatch(fact, place.kind, condition)
                }
                append(RichTest(
                    code: code, dense: place.dense, plane: place.plane, slot: place.slot, text: -1, string: -1,
                    bit: place.bit, operand: operand
                ), fact)
            case .text:
                let code: RichTest.Code
                let string: String
                switch condition {
                case .equals(.text(let value)): (code, string) = (.textEquals, value)
                case .notEquals(.text(let value)): (code, string) = (.textNotEquals, value)
                default: RichConditions.mismatch(fact, place.kind, condition)
                }
                strings.append(string)
                append(RichTest(
                    code: code, dense: place.dense, plane: place.plane, slot: place.slot, text: place.text,
                    string: strings.count - 1, bit: place.bit, operand: StateValue.fingerprint(string)
                ), fact)
            }
        }

        /// A boolean fact beyond the first 32: joins the test of its word.
        @inlinable
        mutating func addFlag(_ place: RichSchema<Fact>.Place, _ required: Bool, _ fact: Fact) {
            let bits = required ? place.bit : 0
            if let index = tests.firstIndex(where: { $0.code == .flags && Int($0.plane) == place.plane }) {
                let old = tests[index]
                precondition(old.bit & place.bit == 0, "RichConditions: \(fact) is given twice")
                tests[index] = RichTest(
                    code: .flags, dense: Int(old.dense), plane: place.plane, slot: -1, text: -1, string: -1,
                    bit: old.bit | place.bit, operand: old.operand | bits
                )
            } else {
                tests.append(RichTest(
                    code: .flags, dense: place.dense / 64 * 64, plane: place.plane, slot: -1, text: -1, string: -1,
                    bit: place.bit, operand: bits
                ))
            }
        }

        @inlinable
        mutating func append(_ test: RichTest, _ fact: Fact) {
            precondition(
                !tests.contains { $0.code != .flags && $0.dense == test.dense },
                "RichConditions: \(fact) is given twice"
            )
            tests.append(test)
        }

        /// The conditions, with the tests in one order whatever order they
        /// were given in, so that two lists of the same conditions are equal.
        @inlinable
        func finished() -> RichConditions {
            guard tests.count > 1 else {
                return RichConditions(care0: care0, bits0: bits0, tests: tests, strings: strings)
            }
            // A word of flags goes before the single facts of that word.
            let sorted = tests.sorted {
                $0.dense != $1.dense ? $0.dense < $1.dense : ($0.code == .flags && $1.code != .flags)
            }
            var ordered: [String] = []
            let renumbered = sorted.map { test -> RichTest in
                guard test.string >= 0 else { return test }
                ordered.append(strings[Int(test.string)])
                return RichTest(
                    code: test.code, dense: Int(test.dense), plane: Int(test.plane), slot: Int(test.slot),
                    text: Int(test.text), string: ordered.count - 1, bit: test.bit, operand: test.operand
                )
            }
            return RichConditions(care0: care0, bits0: bits0, tests: renumbered, strings: ordered)
        }
    }

    @usableFromInline
    static func mismatch(_ fact: Fact, _ kind: FactKind, _ condition: StateCondition) -> Never {
        preconditionFailure("RichConditions: \(fact) is a \(kind) fact and cannot be tested with \(condition)")
    }

    // MARK: Reading back

    /// The conditions as they could be written again. A boolean fact tested
    /// with `.notEquals` reads back as the `.equals` it means; a real reads
    /// back as stored, `-0.0` as `0.0`.
    public var conditions: [Fact: StateCondition] {
        let schema = Fact.schema
        var written: [Fact: StateCondition] = [:]
        func flags(_ care: UInt64, _ bits: UInt64, from first: Int) {
            var remaining = care
            while remaining != 0 {
                let offset = remaining.trailingZeroBitCount
                written[schema.ordered[first + offset]] = .equals(.bool(bits >> UInt64(offset) & 1 == 1))
                remaining &= remaining - 1
            }
        }
        flags(UInt64(care0), UInt64(bits0), from: 0)
        guard let more else { return written }
        for test in more.tests {
            let fact = schema.ordered[Int(test.dense)]
            let integer = Int(Int64(bitPattern: test.operand))
            let real = Double(bitPattern: test.operand)
            switch test.code {
            case .flags:
                flags(test.bit, test.operand, from: Int(test.dense))
                continue
            case .equalsInteger: written[fact] = .equals(.integer(integer))
            case .notEqualsInteger: written[fact] = .notEquals(.integer(integer))
            case .equalsReal: written[fact] = .equals(.real(real))
            case .notEqualsReal: written[fact] = .notEquals(.real(real))
            case .greaterThan: written[fact] = .greaterThan(real)
            case .greaterThanOrEqual: written[fact] = .greaterThanOrEqual(real)
            case .lessThan: written[fact] = .lessThan(real)
            case .lessThanOrEqual: written[fact] = .lessThanOrEqual(real)
            case .textEquals: written[fact] = .equals(.text(more.strings[Int(test.string)]))
            case .textNotEquals: written[fact] = .notEquals(.text(more.strings[Int(test.string)]))
            }
        }
        return written
    }
}

extension RichConditions: ExpressibleByDictionaryLiteral {
    @inlinable
    public init(dictionaryLiteral elements: (Fact, StateCondition)...) {
        var builder = Builder()
        for (fact, condition) in elements { builder.add(condition, on: fact) }
        self = builder.finished()
    }
}

extension RichConditions: CustomStringConvertible {
    public var description: String {
        let schema = Fact.schema
        let written = conditions
        let parts = written.keys.sorted { schema.place(of: $0).dense < schema.place(of: $1).dense }
            .map { "\($0): \(written[$0]!)" }
        return "[" + (parts.isEmpty ? ":" : parts.joined(separator: ", ")) + "]"
    }
}

// MARK: - Effects

/// What an action does to a `RichWorldState`: a change for each of some
/// facts.
///
/// Written as a dictionary literal from fact to `StateEffect`. A bare value
/// stands for "set to it":
///
/// ```swift
/// let gives: RichEffects<Ship> = [.hasCargo: false, .credits: .add(300)]
/// ```
///
/// An effect that cannot be applied to a fact of its kind — `.add` on a
/// boolean fact, a string set into a number — stops the program here, where
/// the effects are made. A boolean fact may be set to a bool; a numeric fact
/// set to a number, added to or subtracted from; a text fact set to a string.
///
/// Like `RichConditions`, effects are made whole: to change some, read them
/// back with `effects`, change the dictionary and make them again.
public struct RichEffects<Fact: RichFact>: Hashable, Sendable {
    /// Which boolean facts among the schema's first 32 are set.
    @usableFromInline let care0: UInt32
    /// What to.
    @usableFromInline let bits0: UInt32
    /// Everything else; `nil` when there is nothing else.
    @usableFromInline let more: More?

    /// The effects that are not the two half-words: changes by dense index, and
    /// the strings of the text effects among them.
    @usableFromInline
    final class More: Sendable {
        @usableFromInline let ops: [RichOp]
        @usableFromInline let strings: [String]

        @inlinable
        init(ops: [RichOp], strings: [String]) {
            self.ops = ops
            self.strings = strings
        }
    }

    /// No effects: applying them changes nothing.
    @inlinable
    public init() {
        care0 = 0
        bits0 = 0
        more = nil
    }

    @inlinable
    init(care0: UInt32, bits0: UInt32, ops: [RichOp], strings: [String]) {
        self.care0 = care0
        self.bits0 = bits0
        self.more = ops.isEmpty ? nil : More(ops: ops, strings: strings)
    }

    /// The effects in `effects`.
    @inlinable
    public init(_ effects: [Fact: StateEffect]) {
        var builder = Builder()
        for (fact, effect) in effects { builder.add(effect, on: fact) }
        self = builder.finished()
    }

    @inlinable
    public static func == (lhs: RichEffects, rhs: RichEffects) -> Bool {
        guard lhs.care0 == rhs.care0, lhs.bits0 == rhs.bits0 else { return false }
        if lhs.more === rhs.more { return true }
        guard let left = lhs.more, let right = rhs.more else { return false }
        return left.ops == right.ops && left.strings == right.strings
    }

    @inlinable
    public func hash(into hasher: inout Hasher) {
        hasher.combine(care0)
        hasher.combine(bits0)
        hasher.combine(more?.ops)
    }

    /// Whether there are no effects.
    @inlinable public var isEmpty: Bool { care0 == 0 && more == nil }

    /// How many facts are changed.
    public var count: Int {
        var total = care0.nonzeroBitCount
        for op in more?.ops ?? [] { total += op.code == .flags ? op.bit.nonzeroBitCount : 1 }
        return total
    }

    // MARK: Compiling

    /// Effects being put together, one fact at a time.
    @usableFromInline
    struct Builder {
        @usableFromInline var care0: UInt32 = 0
        @usableFromInline var bits0: UInt32 = 0
        @usableFromInline var ops: [RichOp] = []
        @usableFromInline var strings: [String] = []

        @inlinable
        init() { assert(RichSchema<Fact>.isMadeOnce, RichSchema<Fact>.madeAgainMessage) }

        @inlinable
        mutating func add(_ effect: StateEffect, on fact: Fact) {
            let place = Fact.schema.place(of: fact)
            switch place.kind {
            case .bool:
                guard case .set(.bool(let value)) = effect else { RichEffects.mismatch(fact, place.kind, effect) }
                if place.dense < 32 {
                    let bit = UInt32(truncatingIfNeeded: place.bit)
                    precondition(care0 & bit == 0, "RichEffects: \(fact) is given twice")
                    care0 |= bit
                    if value { bits0 |= bit }
                } else {
                    addFlag(place, value, fact)
                }
            case .number:
                switch effect {
                case .set(.integer(let value)):
                    append(op(.setInteger, place, operand: UInt64(bitPattern: Int64(value))), fact)
                case .set(.real(let value)):
                    append(op(.setReal, place, operand: StateValue.canonical(value)), fact)
                case .add(let delta):
                    append(adding(delta, place, pinsUpward: delta >= 0, isSubtraction: false), fact)
                case .subtract(let delta):
                    // Not `delta <= 0`: a NaN is neither, and pins as it did.
                    append(adding(-delta, place, pinsUpward: !(delta > 0), isSubtraction: true), fact)
                default:
                    RichEffects.mismatch(fact, place.kind, effect)
                }
            case .text:
                guard case .set(.text(let value)) = effect else { RichEffects.mismatch(fact, place.kind, effect) }
                strings.append(value)
                append(RichOp(
                    code: .setText, dense: place.dense, plane: place.plane, slot: place.slot, text: place.text,
                    string: strings.count - 1, bit: place.bit, operand: StateValue.fingerprint(value)
                ), fact)
            }
        }

        @inlinable
        func op(_ code: RichOp.Code, _ place: RichSchema<Fact>.Place, operand: UInt64) -> RichOp {
            RichOp(
                code: code, dense: place.dense, plane: place.plane, slot: place.slot, text: -1, string: -1,
                bit: place.bit, operand: operand
            )
        }

        @inlinable
        func adding(_ delta: Double, _ place: RichSchema<Fact>.Place, pinsUpward: Bool, isSubtraction: Bool) -> RichOp {
            let whole = StateValue.wholeNumber(delta)
            return RichOp(
                code: .add, dense: place.dense, plane: place.plane, slot: place.slot, text: -1, string: -1,
                // Canonical, as every real is: adding `-0.0` is adding `0.0`.
                bit: place.bit, operand: StateValue.canonical(delta),
                whole: whole ?? 0, isWhole: whole != nil, pinsUpward: pinsUpward, isSubtraction: isSubtraction
            )
        }

        @inlinable
        mutating func addFlag(_ place: RichSchema<Fact>.Place, _ value: Bool, _ fact: Fact) {
            let bits = value ? place.bit : 0
            if let index = ops.firstIndex(where: { $0.code == .flags && Int($0.plane) == place.plane }) {
                let old = ops[index]
                precondition(old.bit & place.bit == 0, "RichEffects: \(fact) is given twice")
                ops[index] = RichOp(
                    code: .flags, dense: Int(old.dense), plane: place.plane, slot: -1, text: -1, string: -1,
                    bit: old.bit | place.bit, operand: old.operand | bits
                )
            } else {
                ops.append(RichOp(
                    code: .flags, dense: place.dense / 64 * 64, plane: place.plane, slot: -1, text: -1, string: -1,
                    bit: place.bit, operand: bits
                ))
            }
        }

        @inlinable
        mutating func append(_ op: RichOp, _ fact: Fact) {
            precondition(
                !ops.contains { $0.code != .flags && $0.dense == op.dense },
                "RichEffects: \(fact) is given twice"
            )
            ops.append(op)
        }

        @inlinable
        func finished() -> RichEffects {
            guard ops.count > 1 else {
                return RichEffects(care0: care0, bits0: bits0, ops: ops, strings: strings)
            }
            let sorted = ops.sorted {
                $0.dense != $1.dense ? $0.dense < $1.dense : ($0.code == .flags && $1.code != .flags)
            }
            var ordered: [String] = []
            let renumbered = sorted.map { op -> RichOp in
                // Only a text effect has a string, and it has nothing else
                // that a plain copy would lose.
                guard op.string >= 0 else { return op }
                ordered.append(strings[Int(op.string)])
                return RichOp(
                    code: op.code, dense: Int(op.dense), plane: Int(op.plane), slot: Int(op.slot),
                    text: Int(op.text), string: ordered.count - 1, bit: op.bit, operand: op.operand
                )
            }
            return RichEffects(care0: care0, bits0: bits0, ops: renumbered, strings: ordered)
        }
    }

    @usableFromInline
    static func mismatch(_ fact: Fact, _ kind: FactKind, _ effect: StateEffect) -> Never {
        preconditionFailure("RichEffects: \(fact) is a \(kind) fact and cannot take \(effect)")
    }

    // MARK: Reading back

    /// The effects as they could be written again; a real, whether a value
    /// or an amount, reads back as stored, `-0.0` as `0.0`.
    public var effects: [Fact: StateEffect] {
        let schema = Fact.schema
        var written: [Fact: StateEffect] = [:]
        func flags(_ care: UInt64, _ bits: UInt64, from first: Int) {
            var remaining = care
            while remaining != 0 {
                let offset = remaining.trailingZeroBitCount
                written[schema.ordered[first + offset]] = .set(.bool(bits >> UInt64(offset) & 1 == 1))
                remaining &= remaining - 1
            }
        }
        flags(UInt64(care0), UInt64(bits0), from: 0)
        guard let more else { return written }
        for op in more.ops {
            let fact = schema.ordered[Int(op.dense)]
            let delta = Double(bitPattern: op.operand)
            switch op.code {
            case .flags: flags(op.bit, op.operand, from: Int(op.dense))
            case .setInteger: written[fact] = .set(.integer(Int(Int64(bitPattern: op.operand))))
            case .setReal: written[fact] = .set(.real(delta))
            // `0 - delta` and not `-delta`: nothing is stored as `-0.0`.
            case .add: written[fact] = op.isSubtraction ? .subtract(0 - delta) : .add(delta)
            case .setText: written[fact] = .set(.text(more.strings[Int(op.string)]))
            }
        }
        return written
    }
}

extension RichEffects: ExpressibleByDictionaryLiteral {
    @inlinable
    public init(dictionaryLiteral elements: (Fact, StateEffect)...) {
        var builder = Builder()
        for (fact, effect) in elements { builder.add(effect, on: fact) }
        self = builder.finished()
    }
}

extension RichEffects: CustomStringConvertible {
    public var description: String {
        let schema = Fact.schema
        let written = effects
        let parts = written.keys.sorted { schema.place(of: $0).dense < schema.place(of: $1).dense }
            .map { "\($0): \(written[$0]!)" }
        return "[" + (parts.isEmpty ? ":" : parts.joined(separator: ", ")) + "]"
    }
}
