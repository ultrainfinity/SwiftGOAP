/// A world state over a closed list of facts, each a boolean, a number or a
/// string.
///
/// Use it when the world has quantities — credits, fuel, distance — or names.
/// The facts are the cases of a type of your own that conforms to `RichFact`:
///
/// ```swift
/// var state: RichWorldState<Ship> = [.docked: true, .credits: 500, .location: "Earth"]
/// state[.credits]            // .integer(500)
/// state.number(.credits)     // 500.0
/// state[.fuel]               // nil: nothing is known about it yet
/// state[.fuel] = 80
/// ```
///
/// A fact that was never given a value is unknown, and an unknown fact
/// satisfies no condition, not even `.notEquals`.
///
/// For a world of nothing but boolean facts, at most 64 of them,
/// `BooleanWorldState` is the simpler choice and a little faster.
///
/// **How it is stored.** See `RichSchema`: two bit planes over all the
/// facts, and a word of value for each numeric or text fact. Boolean facts
/// cost a bit each, so a state is no dearer to copy or compare for having
/// many of them. A number is an integer or a real and says which; a real is
/// stored so that equal reals are the same bits — `-0.0` as `0.0`, every NaN
/// as one NaN — which makes a state holding a NaN equal to itself. Text is
/// kept as the string, beside a word that lets two different strings be told
/// apart without comparing them.
public struct RichWorldState<Fact: RichFact>: PinnableWorldState, Sendable {
    public typealias Conditions = RichConditions<Fact>
    public typealias Effects = RichEffects<Fact>

    /// Which of the schema's first 64 facts are known.
    @usableFromInline var known0: UInt64
    /// For those: a boolean fact's value, or "is a real" for a number.
    @usableFromInline var truth0: UInt64
    /// Everything else: the planes of the facts beyond the 64th, a word of
    /// value for each numeric and text fact, and the strings. It holds no
    /// buffer for a schema of at most 64 facts, all boolean, which has
    /// nothing else — a state over such a schema is three plain words.
    ///
    /// Shared between a state and its copies until one of them writes to it.
    @usableFromInline var storage: RichStorage

    // MARK: Creating a state

    /// A state in which nothing is known.
    @inlinable
    public init() {
        known0 = 0
        truth0 = 0
        storage = Fact.schema.emptyStorage
    }

    /// A state holding `values`, every other fact unknown. A value of the
    /// wrong kind for its fact stops the program.
    @inlinable
    public init(_ values: [Fact: StateValue]) {
        self.init()
        for (fact, value) in values { store(value, at: Fact.schema.place(of: fact), fact) }
    }

    // MARK: Reading and changing facts

    /// The value of `fact`, or `nil` if it is unknown. Setting `nil` makes
    /// the fact unknown; setting a value of the wrong kind stops the program.
    @inlinable
    public subscript(fact: Fact) -> StateValue? {
        get { value(at: Fact.schema.place(of: fact)) }
        set { store(newValue, at: Fact.schema.place(of: fact), fact) }
    }

    /// The value of a boolean fact, or `nil` if it is unknown or not boolean.
    @inlinable
    public func bool(_ fact: Fact) -> Bool? {
        let place = Fact.schema.place(of: fact)
        guard place.kind == .bool, isKnown(place) else { return nil }
        return truth(place)
    }

    /// The value of a numeric fact as a `Double`, or `nil` if it is unknown
    /// or not numeric.
    @inlinable
    public func number(_ fact: Fact) -> Double? {
        let place = Fact.schema.place(of: fact)
        guard place.kind == .number, isKnown(place) else { return nil }
        let word = storage[place.slot]
        return truth(place) ? Double(bitPattern: word) : Double(Int(Int64(bitPattern: word)))
    }

    /// The value of a numeric fact that holds an integer, or `nil` if it is
    /// unknown, holds a real, or is not numeric.
    @inlinable
    public func integer(_ fact: Fact) -> Int? {
        let place = Fact.schema.place(of: fact)
        guard place.kind == .number, isKnown(place), !truth(place) else { return nil }
        return Int(Int64(bitPattern: storage[place.slot]))
    }

    /// The value of a text fact, or `nil` if it is unknown or not text.
    @inlinable
    public func text(_ fact: Fact) -> String? {
        let place = Fact.schema.place(of: fact)
        guard place.kind == .text, isKnown(place) else { return nil }
        return storage.texts[place.text]
    }

    /// Every known fact with its value.
    public var values: [Fact: StateValue] {
        let schema = Fact.schema
        var all: [Fact: StateValue] = [:]
        for fact in schema.ordered {
            if let value = value(at: schema.place(of: fact)) { all[fact] = value }
        }
        return all
    }

    // MARK: Storage

    @inlinable
    func isKnown(_ place: RichSchema<Fact>.Place) -> Bool {
        (place.plane < 0 ? known0 : storage[place.plane]) & place.bit != 0
    }

    @inlinable
    func truth(_ place: RichSchema<Fact>.Place) -> Bool {
        (place.plane < 0 ? truth0 : storage[place.plane + 1]) & place.bit != 0
    }

    @inlinable
    func value(at place: RichSchema<Fact>.Place) -> StateValue? {
        guard isKnown(place) else { return nil }
        switch place.kind {
        case .bool:
            return .bool(truth(place))
        case .number:
            let word = storage[place.slot]
            return truth(place) ? .real(Double(bitPattern: word)) : .integer(Int(Int64(bitPattern: word)))
        case .text:
            return .text(storage.texts[place.text])
        }
    }

    /// Writes one word of the storage, keeping its hash in step.
    @inlinable
    mutating func write(_ word: UInt64, at index: Int) {
        let old = storage[index]
        guard old != word else { return }
        storage.write(word, at: index, adding: RichSchema<Fact>.mix(index, word) &- RichSchema<Fact>.mix(index, old))
    }

    @inlinable
    mutating func write(_ string: String, atText index: Int) {
        storage.write(string, atText: index)
    }

    /// Sets the two plane bits of a fact.
    @inlinable
    mutating func mark(_ plane: Int, _ bit: UInt64, known: Bool, truth: Bool) {
        if plane < 0 {
            known0 = known ? known0 | bit : known0 & ~bit
            truth0 = truth ? truth0 | bit : truth0 & ~bit
        } else {
            let knownWord = storage[plane]
            let truthWord = storage[plane + 1]
            write(known ? knownWord | bit : knownWord & ~bit, at: plane)
            write(truth ? truthWord | bit : truthWord & ~bit, at: plane + 1)
        }
    }

    /// Gives a fact a value, or none. An unknown fact has both its bits
    /// and its value word at zero, so that equal states are equal words.
    @inlinable
    mutating func store(_ value: StateValue?, at place: RichSchema<Fact>.Place, _ fact: Fact) {
        switch (place.kind, value) {
        case (_, nil):
            mark(place.plane, place.bit, known: false, truth: false)
            if place.slot >= 0 { write(0, at: place.slot) }
            if place.text >= 0 { write("", atText: place.text) }
        case (.bool, .bool(let flag)?):
            mark(place.plane, place.bit, known: true, truth: flag)
        case (.number, .integer(let integer)?):
            mark(place.plane, place.bit, known: true, truth: false)
            write(UInt64(bitPattern: Int64(integer)), at: place.slot)
        case (.number, .real(let real)?):
            mark(place.plane, place.bit, known: true, truth: true)
            write(StateValue.canonical(real), at: place.slot)
        case (.text, .text(let string)?):
            mark(place.plane, place.bit, known: true, truth: false)
            write(StateValue.fingerprint(string), at: place.slot)
            write(string, atText: place.text)
        default:
            preconditionFailure("RichWorldState: \(fact) is a \(place.kind) fact and cannot hold \(value!)")
        }
    }

    // MARK: WorldState

    /// Whether every condition holds. A fact that is unknown satisfies no
    /// condition, `.notEquals` included.
    @inlinable
    public func satisfies(_ conditions: RichConditions<Fact>) -> Bool {
        let care = UInt64(conditions.care0)
        guard (truth0 ^ UInt64(conditions.bits0)) & care == 0, known0 & care == care else { return false }
        guard let more = conditions.more else { return true }
        for index in more.tests.indices where failures(of: more.tests[index], in: more) != 0 {
            return false
        }
        return true
    }

    /// How many of the conditions do not hold: each fact that is unknown or
    /// not as asked counts one, however far a number is from its threshold.
    @inlinable
    public func heuristicDistance(to conditions: RichConditions<Fact>) -> Int {
        // A boolean fact is not as asked if it is unknown or differs.
        var unsatisfied = (UInt64(conditions.care0) & (~known0 | (truth0 ^ UInt64(conditions.bits0)))).nonzeroBitCount
        guard let more = conditions.more else { return unsatisfied }
        for index in more.tests.indices {
            unsatisfied += failures(of: more.tests[index], in: more)
        }
        return unsatisfied
    }

    /// How many of the facts `test` is about are not as it asks: 0 or 1,
    /// or up to 64 for a word of boolean facts.
    @inlinable
    func failures(of test: RichTest, in conditions: RichConditions<Fact>.More) -> Int {
        let plane = Int(test.plane)
        let known = plane < 0 ? known0 : storage[plane]
        let truth = plane < 0 ? truth0 : storage[plane + 1]
        if test.code == .flags {
            return (test.bit & (~known | (truth ^ test.operand))).nonzeroBitCount
        }
        // Unknown: nothing is satisfied, `notEquals` included.
        guard known & test.bit != 0 else { return 1 }
        let word = storage[Int(test.slot)]
        let isReal = truth & test.bit != 0
        let holds: Bool
        switch test.code {
        case .flags:
            holds = true
        case .equalsInteger, .notEqualsInteger:
            // Two integers compare exactly; a real against an integer as numbers.
            let target = Int(Int64(bitPattern: test.operand))
            let equal = isReal ? Double(bitPattern: word) == Double(target) : Int(Int64(bitPattern: word)) == target
            holds = equal == (test.code == .equalsInteger)
        case .equalsReal, .notEqualsReal:
            let target = Double(bitPattern: test.operand)
            let equal = (isReal ? Double(bitPattern: word) : Double(Int(Int64(bitPattern: word)))) == target
            holds = equal == (test.code == .equalsReal)
        case .greaterThan, .greaterThanOrEqual, .lessThan, .lessThanOrEqual:
            let number = isReal ? Double(bitPattern: word) : Double(Int(Int64(bitPattern: word)))
            let threshold = Double(bitPattern: test.operand)
            switch test.code {
            case .greaterThan: holds = number > threshold
            case .greaterThanOrEqual: holds = number >= threshold
            case .lessThan: holds = number < threshold
            default: holds = number <= threshold
            }
        case .textEquals, .textNotEquals:
            // The word settles most differences; the strings settle the rest.
            let equal = word == test.operand
                && storage.texts[Int(test.text)] == conditions.strings[Int(test.string)]
            holds = equal == (test.code == .textEquals)
        }
        return holds ? 0 : 1
    }

    /// The state the effects leave; facts they do not name are as they
    /// were. A number that is added to stays an integer when the amount is
    /// whole and the sum fits an `Int`, and becomes a real otherwise. Adding
    /// to, or subtracting from, a fact that is unknown stops the program.
    @inlinable
    public func applying(_ effects: RichEffects<Fact>) -> RichWorldState {
        var next = self
        let care = UInt64(effects.care0)
        next.known0 |= care
        next.truth0 = (truth0 & ~care) | UInt64(effects.bits0)
        if let more = effects.more { next.apply(more) }
        return next
    }

    /// The effects that are not the two words of `RichEffects`.
    @inlinable
    mutating func apply(_ effects: RichEffects<Fact>.More) {
        for index in effects.ops.indices {
            let op = effects.ops[index]
            let plane = Int(op.plane)
            switch op.code {
            case .flags:
                if plane < 0 {
                    known0 |= op.bit
                    truth0 = (truth0 & ~op.bit) | op.operand
                } else {
                    write(storage[plane] | op.bit, at: plane)
                    write((storage[plane + 1] & ~op.bit) | op.operand, at: plane + 1)
                }
            case .setInteger:
                mark(plane, op.bit, known: true, truth: false)
                write(op.operand, at: Int(op.slot))
            case .setReal:
                mark(plane, op.bit, known: true, truth: true)
                write(op.operand, at: Int(op.slot))
            case .add:
                let known = plane < 0 ? known0 : storage[plane]
                let truth = plane < 0 ? truth0 : storage[plane + 1]
                if known & op.bit == 0 { Self.addingToUnknown(op) }
                let word = storage[Int(op.slot)]
                let delta = Double(bitPattern: op.operand)
                if truth & op.bit != 0 {
                    write(StateValue.canonical(Double(bitPattern: word) + delta), at: Int(op.slot))
                } else {
                    // Stays an integer if the amount is whole and the sum
                    // fits; otherwise the fact becomes a real.
                    let integer = Int(Int64(bitPattern: word))
                    let (sum, overflowed) = integer.addingReportingOverflow(op.whole)
                    if op.isWhole && !overflowed {
                        write(UInt64(bitPattern: Int64(sum)), at: Int(op.slot))
                    } else {
                        mark(plane, op.bit, known: true, truth: true)
                        write(StateValue.canonical(Double(integer) + delta), at: Int(op.slot))
                    }
                }
            case .setText:
                mark(plane, op.bit, known: true, truth: false)
                write(op.operand, at: Int(op.slot))
                write(effects.strings[Int(op.string)], atText: Int(op.text))
            }
        }
    }

    @usableFromInline
    static func addingToUnknown(_ op: RichOp) -> Never {
        preconditionFailure(
            "RichWorldState: cannot add to or subtract from \(Fact.schema.ordered[Int(op.dense)]), "
                + "which is unknown. Give it a value with .set first."
        )
    }

    /// Goal conditions for `effects`, read off this state — the state the
    /// effects produce. A fact that was set must equal its value here. A fact
    /// that was added to must be at least its value here, and one that was
    /// subtracted from at most, so delivering more than the declared change
    /// still satisfies the goal. Stops the program if a fact the effects name
    /// is unknown — there is no value to pin it to.
    public func conditions(pinning effects: RichEffects<Fact>) -> RichConditions<Fact> {
        let schema = Fact.schema
        func unknown(_ dense: Int) -> Never {
            preconditionFailure(
                "RichWorldState: cannot pin \(schema.ordered[dense]), which is unknown. "
                    + "Give it a value with .set before pinning an effect on it."
            )
        }

        let care = UInt64(effects.care0)
        if known0 & care != care { unknown((care & ~known0).trailingZeroBitCount) }
        var tests: [RichTest] = []
        var strings: [String] = []
        for op in effects.more?.ops ?? [] {
            let plane = Int(op.plane)
            let known = plane < 0 ? known0 : storage[plane]
            let truth = plane < 0 ? truth0 : storage[plane + 1]
            if known & op.bit != op.bit {
                // For a word of flags, `dense` is the word's first fact.
                unknown(Int(op.dense) + (op.code == .flags ? (op.bit & ~known).trailingZeroBitCount : 0))
            }

            func test(_ code: RichTest.Code, operand: UInt64, string: Int = -1) -> RichTest {
                RichTest(
                    code: code, dense: Int(op.dense), plane: plane, slot: Int(op.slot), text: Int(op.text),
                    string: string, bit: op.bit, operand: operand
                )
            }
            switch op.code {
            case .flags:
                tests.append(test(.flags, operand: truth & op.bit))
            case .setInteger, .setReal:
                let word = storage[Int(op.slot)]
                tests.append(test(truth & op.bit != 0 ? .equalsReal : .equalsInteger, operand: word))
            case .add:
                let word = storage[Int(op.slot)]
                let reached = truth & op.bit != 0 ? Double(bitPattern: word) : Double(Int(Int64(bitPattern: word)))
                tests.append(test(
                    op.pinsUpward ? .greaterThanOrEqual : .lessThanOrEqual,
                    operand: StateValue.canonical(reached)
                ))
            case .setText:
                strings.append(storage.texts[Int(op.text)])
                tests.append(test(
                    .textEquals, operand: storage[Int(op.slot)], string: strings.count - 1
                ))
            }
        }
        return RichConditions(
            care0: effects.care0, bits0: UInt32(truncatingIfNeeded: truth0 & care), tests: tests, strings: strings
        )
    }

    // MARK: Equality and hashing

    /// Whether two states know the same facts and hold the same values. An
    /// integer and a real of the same value are different states; a NaN is
    /// equal to a NaN.
    @inlinable
    public static func == (lhs: RichWorldState, rhs: RichWorldState) -> Bool {
        // The two words first: almost every pair of different states over
        // a schema of booleans differs there.
        lhs.known0 == rhs.known0 && lhs.truth0 == rhs.truth0 && RichStorage.same(lhs.storage, rhs.storage)
    }

    @inlinable
    public func hash(into hasher: inout Hasher) {
        hasher.combine(known0)
        hasher.combine(truth0)
        if storage.buffer != nil { hasher.combine(storage.hash) }
    }

    /// The two words every state has, multiplied together as
    /// `BooleanWorldState` multiplies its two, and the hash the storage keeps
    /// of the rest. Nothing is walked: the cost does not depend on how many
    /// facts the state has.
    @inlinable
    public var searchHash: UInt64 {
        let product = (known0 ^ 0xC2B2_AE3D_27D4_EB4F).multipliedFullWidth(by: truth0 ^ 0x1656_67B1_9E37_79F9)
        let planes = product.high ^ product.low ^ known0 ^ (truth0 << 32 | truth0 >> 32)
        return storage.buffer == nil ? planes : planes ^ storage.hash
    }

    /// This state with storage of its own: equal to it, and sharing nothing
    /// with it or with its other copies.
    ///
    /// A state with numbers, text or more than 64 facts keeps them in
    /// storage its copies share, and each copy is a reference counted
    /// there. Searches on several threads from copies of one state all
    /// count in one place; give each the state unshared, on the thread
    /// that searches, and they do not. `GOAPPlanScheduler` does.
    ///
    /// A schema with text facts shares more widely than that: the list of
    /// a state's strings is one list for every state in which no text was
    /// ever written, however the states were made, and a state that writes
    /// a number takes a reference to it. The unshared state has a list of
    /// its own as well, and strings of its own in it.
    ///
    /// What a search writes into a state is another matter: a long string
    /// in an action's effects is the action's, and every state it is
    /// written to refers to it, on whatever thread.
    ///
    /// It costs one allocation, with text another for the list and one for
    /// each string of more than 15 bytes, and nothing for a schema of at
    /// most 64 boolean facts, which has no storage to share.
    @inlinable
    public func unshared() -> RichWorldState {
        var copy = self
        copy.storage = storage.unshared()
        return copy
    }
}

// MARK: - Part of a state

/// Some of a fact type's facts, as the places a state has to clear to be
/// left with those alone. Worked out once for many states; see
/// `RichWorldState.keeping(_:)`.
@usableFromInline
struct RichSelection<Fact: RichFact>: Sendable {
    /// The chosen facts among the schema's first 64.
    @usableFromInline let kept0: UInt64
    /// For each pair of plane words in storage that loses a fact: where its
    /// `known` word is, and the chosen facts of that word.
    @usableFromInline let planes: [Plane]
    /// The value words of the numeric and text facts left out.
    @usableFromInline let slots: [Int]
    /// The strings of the text facts left out.
    @usableFromInline let texts: [Int]

    @usableFromInline
    struct Plane: Sendable {
        @usableFromInline let index: Int
        @usableFromInline let kept: UInt64
    }

    @usableFromInline
    init(_ facts: Set<Fact>) {
        let schema = Fact.schema
        var kept = [UInt64](repeating: 0, count: Swift.max(1, (schema.ordered.count + 63) / 64))
        var present = kept
        var slots: [Int] = []
        var texts: [Int] = []
        for fact in schema.ordered {
            let place = schema.place(of: fact)
            present[place.dense / 64] |= place.bit
            if facts.contains(fact) {
                kept[place.dense / 64] |= place.bit
            } else {
                if place.slot >= 0 { slots.append(place.slot) }
                if place.text >= 0 { texts.append(place.text) }
            }
        }
        var planes: [Plane] = []
        for word in 1..<kept.count where kept[word] != present[word] {
            planes.append(Plane(index: 2 * (word - 1), kept: kept[word]))
        }
        self.kept0 = kept[0]
        self.planes = planes
        self.slots = slots
        self.texts = texts
    }
}

extension RichWorldState {
    /// This state with only the facts of `selection` known: what the others
    /// held is forgotten. A state that knew none of the others to begin with
    /// comes back sharing its storage.
    @inlinable
    func keeping(_ selection: RichSelection<Fact>) -> RichWorldState {
        var kept = self
        kept.known0 &= selection.kept0
        kept.truth0 &= selection.kept0
        for plane in selection.planes {
            kept.write(storage[plane.index] & plane.kept, at: plane.index)
            kept.write(storage[plane.index + 1] & plane.kept, at: plane.index + 1)
        }
        // An unknown fact has its value word at zero, and no string.
        for slot in selection.slots { kept.write(0, at: slot) }
        for text in selection.texts { kept.write("", atText: text) }
        return kept
    }
}

// MARK: - Storage

/// What a state's storage keeps beside its words.
@usableFromInline
struct RichStorageHeader {
    /// The sum of `RichSchema.mix` over the words: what they add to a
    /// state's hash, corrected as words change so that hashing a state
    /// never walks them.
    @usableFromInline var hash: UInt64
    /// How many words there are.
    @usableFromInline let count: Int
    /// The strings of the text facts.
    @usableFromInline var texts: [String]

    @inlinable
    init(hash: UInt64, count: Int, texts: [String]) {
        self.hash = hash
        self.count = count
        self.texts = texts
    }
}

/// The part of a `RichWorldState` that does not fit its two words: a header
/// and then the words, in one allocation, or nothing at all for a schema
/// that has nothing else.
///
/// A state shares it with its copies and writes to it only when it is the
/// sole owner, copying it first otherwise. That is why it is `Sendable`
/// though it refers to something mutable: nothing that is shared is ever
/// written.
@usableFromInline
struct RichStorage: @unchecked Sendable {
    @usableFromInline var buffer: ManagedBuffer<RichStorageHeader, UInt64>?

    /// No storage.
    @inlinable
    init() { buffer = nil }

    /// Storage of `count` zero words; none if `count` is 0.
    @inlinable
    init(zeros count: Int, hash: UInt64, texts: [String]) {
        guard count > 0 else {
            buffer = nil
            return
        }
        let made = ManagedBuffer<RichStorageHeader, UInt64>.create(minimumCapacity: count) { _ in
            RichStorageHeader(hash: hash, count: count, texts: texts)
        }
        made.withUnsafeMutablePointerToElements { $0.initialize(repeating: 0, count: count) }
        buffer = made
    }

    // The header is read and written through its address, never as
    // `buffer.header`: that is a stored property of a class, and every
    // access to one is checked at run time for overlapping another, which
    // cost a sixth of a search over numbers. Nothing here can overlap — a
    // buffer is written only by its sole owner.

    @inlinable
    subscript(index: Int) -> UInt64 {
        let buffer = buffer.unsafelyUnwrapped
        assert(index >= 0 && index < count)
        return buffer.withUnsafeMutablePointerToElements { $0[index] }
    }

    /// How many words there are.
    @inlinable
    var count: Int { buffer.unsafelyUnwrapped.withUnsafeMutablePointerToHeader { $0.pointee.count } }

    /// What the words add to the state's hash.
    @inlinable
    var hash: UInt64 { buffer.unsafelyUnwrapped.withUnsafeMutablePointerToHeader { $0.pointee.hash } }

    @inlinable
    var texts: [String] { buffer.unsafelyUnwrapped.withUnsafeMutablePointerToHeader { $0.pointee.texts } }

    /// The buffer, this storage's alone: copied first if it is shared.
    @inlinable
    mutating func owned() -> ManagedBuffer<RichStorageHeader, UInt64> {
        if !isKnownUniquelyReferenced(&buffer) {
            let shared = buffer.unsafelyUnwrapped
            let header = shared.withUnsafeMutablePointerToHeader { $0.pointee }
            let count = header.count
            let copy = ManagedBuffer<RichStorageHeader, UInt64>.create(minimumCapacity: count) { _ in header }
            shared.withUnsafeMutablePointerToElements { source in
                copy.withUnsafeMutablePointerToElements { $0.initialize(from: source, count: count) }
            }
            buffer = copy
        }
        return buffer.unsafelyUnwrapped
    }

    /// Storage that holds what this one does and is nobody else's: a copy
    /// of the buffer whether or not it is shared, of the array of strings,
    /// which a copied header would otherwise still share, and of the
    /// strings in it. A string too long to be kept in its own two words
    /// refers to its characters, and a state that writes any text copies
    /// the array and counts a reference in every string there; made again
    /// from its bytes, a string is the same text held by nobody else.
    @inlinable
    func unshared() -> RichStorage {
        guard let shared = buffer else { return self }
        var header = shared.withUnsafeMutablePointerToHeader { $0.pointee }
        if !header.texts.isEmpty { header.texts = header.texts.map { String(decoding: $0.utf8, as: UTF8.self) } }
        let count = header.count
        let copy = ManagedBuffer<RichStorageHeader, UInt64>.create(minimumCapacity: count) { _ in header }
        shared.withUnsafeMutablePointerToElements { source in
            copy.withUnsafeMutablePointerToElements { $0.initialize(from: source, count: count) }
        }
        var own = RichStorage()
        own.buffer = copy
        return own
    }

    /// Writes a word and moves the hash by `change`.
    @inlinable
    mutating func write(_ word: UInt64, at index: Int, adding change: UInt64) {
        let owned = owned()
        owned.withUnsafeMutablePointerToElements { $0[index] = word }
        owned.withUnsafeMutablePointerToHeader { $0.pointee.hash = $0.pointee.hash &+ change }
    }

    /// Writes a string, unless it is the one already there: a state that
    /// is told what it holds stays shared with its copies.
    @inlinable
    mutating func write(_ string: String, atText index: Int) {
        let unchanged = buffer.unsafelyUnwrapped.withUnsafeMutablePointerToHeader { $0.pointee.texts[index] == string }
        if unchanged { return }
        owned().withUnsafeMutablePointerToHeader { $0.pointee.texts[index] = string }
    }

    /// Whether two states' storage holds the same facts.
    @inlinable
    static func same(_ lhs: RichStorage, _ rhs: RichStorage) -> Bool {
        // The same buffer, or none on either side.
        if lhs.buffer === rhs.buffer { return true }
        guard let left = lhs.buffer, let right = rhs.buffer else { return false }
        let count = lhs.count
        guard lhs.hash == rhs.hash, count == rhs.count else { return false }
        let wordsMatch = left.withUnsafeMutablePointerToElements { leftWords in
            right.withUnsafeMutablePointerToElements { rightWords in
                for index in 0..<count where leftWords[index] != rightWords[index] { return false }
                return true
            }
        }
        // Equal words mean equal fingerprints; the strings settle it.
        return wordsMatch && left.withUnsafeMutablePointerToHeader { leftHeader in
            right.withUnsafeMutablePointerToHeader { leftHeader.pointee.texts == $0.pointee.texts }
        }
    }
}

// MARK: - Literals and printing

extension RichWorldState: ExpressibleByDictionaryLiteral {
    @inlinable
    public init(dictionaryLiteral elements: (Fact, StateValue)...) {
        self.init()
        for (fact, value) in elements { store(value, at: Fact.schema.place(of: fact), fact) }
    }
}

// `print` and `dump` show a state as its known facts, in the order they are
// declared in.
extension RichWorldState: CustomReflectable {
    public var customMirror: Mirror {
        let known = values
        let children = known.keys.sorted { $0.factIndex < $1.factIndex }.map { fact -> Mirror.Child in
            (label: "\(fact)", value: known[fact]!)
        }
        return Mirror(self, children: children, displayStyle: .struct)
    }
}
