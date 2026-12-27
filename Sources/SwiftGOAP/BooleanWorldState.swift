/// A bitmask-backed world state with up to 64 boolean facts.
///
/// Each fact is a single bit indexed `0..<64`. `bits` stores the value of every
/// fact; `mask` records which bits the value carries information about. Bits
/// outside `mask` are "don't care" — useful for partial conditions and partial
/// effects. A fully-defined state has `mask` set on every relevant bit.
///
/// The type maintains the invariant `bits & ~mask == 0`: a bit cannot be
/// "true" if it's outside the mask. Direct construction sanitizes the inputs
/// to preserve this; otherwise satisfaction checks could be fooled by phantom
/// bits with no semantic value.
///
/// Use this state type when speed matters and the world's facts are all
/// boolean. All comparisons and updates run in O(1) on a single 64-bit word.
public struct BooleanWorldState: PinnableWorldState, Sendable {
    public typealias Conditions = BooleanWorldState
    public typealias Effects = BooleanWorldState

    /// Bit values for the represented facts. Bit `i` is the value of fact `i`.
    /// Read-only externally so the invariant `bits & ~mask == 0` can't be
    /// broken by direct assignment — go through `init`, `set`, or `clear`.
    @inlinable public var bits: UInt64 { _bits }
    /// Which bits carry meaningful information. Bits outside `mask` are "don't
    /// care" for satisfaction and "no effect" for application. Read-only
    /// externally for the same reason as `bits`.
    @inlinable public var mask: UInt64 { _mask }

    // The storage behind `bits` and `mask`. Internal, and visible to inlined
    // code so that a client's build can see through every operation below
    // without the properties themselves becoming settable.
    @usableFromInline var _bits: UInt64
    @usableFromInline var _mask: UInt64

    @inlinable
    public init(bits: UInt64 = 0, mask: UInt64 = 0) {
        // Enforce invariant: bits set outside mask are meaningless and would
        // make `satisfies` produce wrong answers, so we drop them on the way in.
        self._bits = bits & mask
        self._mask = mask
    }

    /// Sets fact `index` to `value`, marking it as cared-about.
    @inlinable
    public mutating func set(_ index: Int, to value: Bool) {
        precondition((0..<64).contains(index), "fact index must be in 0..<64")
        let bit = UInt64(1) << index
        _mask |= bit
        if value { _bits |= bit } else { _bits &= ~bit }
    }

    /// Clears the bit at `index` so it becomes "don't care".
    @inlinable
    public mutating func clear(_ index: Int) {
        precondition((0..<64).contains(index), "fact index must be in 0..<64")
        let bit = UInt64(1) << index
        _mask &= ~bit
        _bits &= ~bit
    }

    /// Returns the value of fact `index`, or `nil` if it's "don't care".
    @inlinable
    public func get(_ index: Int) -> Bool? {
        precondition((0..<64).contains(index), "fact index must be in 0..<64")
        let bit = UInt64(1) << index
        guard (_mask & bit) != 0 else { return nil }
        return (_bits & bit) != 0
    }

    /// Builds a state from a list of `(index, value)` pairs. Bits not in the
    /// list are left "don't care". For closed-world semantics where every
    /// unspecified bit means `false`, set `mask = .max` directly on the result.
    public static func facts(_ pairs: [(Int, Bool)]) -> BooleanWorldState {
        var s = BooleanWorldState()
        for (i, v) in pairs { s.set(i, to: v) }
        return s
    }

    @inlinable
    public func satisfies(_ conditions: BooleanWorldState) -> Bool {
        let care = conditions._mask
        return (_bits & care) == (conditions._bits & care)
    }

    @inlinable
    public func applying(_ effects: BooleanWorldState) -> BooleanWorldState {
        let care = effects._mask
        let newBits = (_bits & ~care) | (effects._bits & care)
        let newMask = _mask | care
        return BooleanWorldState(bits: newBits, mask: newMask)
    }

    @inlinable
    public func conditions(pinning effects: BooleanWorldState) -> BooleanWorldState {
        BooleanWorldState(bits: _bits & effects._mask, mask: effects._mask)
    }

    @inlinable
    public func heuristicDistance(to conditions: BooleanWorldState) -> Int {
        let care = conditions._mask
        let diff = (_bits ^ conditions._bits) & care
        return diff.nonzeroBitCount
    }
}

// MARK: - Equality and hashing

// Written out, where the compiler would have provided them, so that they can
// be inlined: the search asks both of every state it reaches. They are what
// the compiler's own would be — both words, in the order they are stored.
extension BooleanWorldState {
    @inlinable
    public static func == (lhs: BooleanWorldState, rhs: BooleanWorldState) -> Bool {
        lhs._bits == rhs._bits && lhs._mask == rhs._mask
    }

    @inlinable
    public func hash(into hasher: inout Hasher) {
        hasher.combine(_bits)
        hasher.combine(_mask)
    }

    /// The two words multiplied together, each first set off by a constant
    /// of its own, and the two halves of the 128-bit product folded into one.
    ///
    /// One multiplication, where `hash(into:)` runs SipHash over sixteen
    /// bytes. Every bit of either word reaches both halves of the product, so
    /// a difference in the 64th fact spreads as one in the first does, which
    /// a plain multiplication, carrying only upwards, does not manage. Two
    /// different states can still share a value, as with any hash, at about
    /// the rate chance gives.
    ///
    /// The words themselves are folded in last. A product is zero whenever
    /// either factor is, whatever the other: without them every state whose
    /// `mask` happened to be the second constant would hash alike.
    @inlinable
    public var searchHash: UInt64 {
        let product = (_bits ^ 0xC2B2_AE3D_27D4_EB4F).multipliedFullWidth(by: _mask ^ 0x1656_67B1_9E37_79F9)
        return product.high ^ product.low ^ _bits ^ (_mask << 32 | _mask >> 32)
    }
}

// MARK: - What the facts could come to be

extension BooleanWorldState {
    /// For each fact, whether it could come to be true and whether it could
    /// pass for false. A fact that is unknown passes for false, as it does in
    /// `satisfies`, which compares bits and does not ask what the state
    /// knows; it can come to be true only if some action sets it.
    public struct Reachability: Sendable {
        @usableFromInline var mayBeTrue: UInt64
        @usableFromInline var mayBeFalse: UInt64

        @inlinable
        init(mayBeTrue: UInt64, mayBeFalse: UInt64) {
            self.mayBeTrue = mayBeTrue
            self.mayBeFalse = mayBeFalse
        }
    }

    /// The facts as they are here, and then whatever the effects of an
    /// action make of them, for every action whose preconditions could hold
    /// of what has been gathered so far — until a pass over the actions adds
    /// nothing. A pass is a few word operations an action. There is one
    /// pass if no action had to be passed over in it, and otherwise as many
    /// as the longest run of actions each waiting on one listed after it,
    /// plus one.
    @inlinable
    public func reachability<Action: GOAPAction>(
        with actions: [Action]
    ) -> Reachability? where Action.State == BooleanWorldState {
        var mayBeTrue = _bits
        // Not `& _mask`: a fact this state does not know satisfies a
        // condition that it be false, so it counts as one that could be.
        var mayBeFalse = ~_bits
        // Once through. If no action had to be passed over, there is nothing
        // to wait for: that is the usual case, and it is one pass.
        var waiting = false
        for index in actions.indices {
            let needs = actions[index].preconditions
            if needs._bits & ~mayBeTrue == 0 && (~needs._bits & needs._mask) & ~mayBeFalse == 0 {
                let gives = actions[index].effects
                mayBeTrue |= gives._bits
                mayBeFalse |= ~gives._bits & gives._mask
            } else {
                waiting = true
            }
        }
        while waiting {
            let wasTrue = mayBeTrue
            let wasFalse = mayBeFalse
            for index in actions.indices {
                let needs = actions[index].preconditions
                if needs._bits & ~mayBeTrue == 0 && (~needs._bits & needs._mask) & ~mayBeFalse == 0 {
                    let gives = actions[index].effects
                    mayBeTrue |= gives._bits
                    mayBeFalse |= ~gives._bits & gives._mask
                }
            }
            waiting = mayBeTrue != wasTrue || mayBeFalse != wasFalse
        }
        return Reachability(mayBeTrue: mayBeTrue, mayBeFalse: mayBeFalse)
    }

    /// Whether every fact `conditions` wants true could come to be true,
    /// and every fact it wants false could pass for false. Each fact is
    /// asked about by itself, so `true` promises nothing.
    @inlinable
    public static func mayHold(_ conditions: BooleanWorldState, in reachability: Reachability) -> Bool {
        conditions._bits & ~reachability.mayBeTrue == 0
            && (~conditions._bits & conditions._mask) & ~reachability.mayBeFalse == 0
    }
}

// MARK: - Printing

// `print`, `dump` and a failed `XCTAssertEqual` show a state as its two
// words under the names they are read by, not the names they are stored by.
extension BooleanWorldState: CustomReflectable {
    public var customMirror: Mirror {
        Mirror(self, children: ["bits": bits, "mask": mask], displayStyle: .struct)
    }
}

// MARK: - Type-safe fact enums

/// Convenience overloads that accept any `RawRepresentable` whose `RawValue`
/// is `Int`. This lets you define facts as an enum and avoid magic indices:
///
/// ```swift
/// enum Fact: Int { case hasGun, gunLoaded, enemyDead }
/// var s = BooleanWorldState.facts([(Fact.hasGun, true), (.gunLoaded, false)])
/// s.set(Fact.enemyDead, to: false)
/// s.get(Fact.hasGun)    // → Optional(true)
/// ```
extension BooleanWorldState {
    public static func facts<F: RawRepresentable>(_ pairs: [(F, Bool)]) -> BooleanWorldState
    where F.RawValue == Int {
        facts(pairs.map { ($0.0.rawValue, $0.1) })
    }

    @inlinable
    public mutating func set<F: RawRepresentable>(_ fact: F, to value: Bool)
    where F.RawValue == Int {
        set(fact.rawValue, to: value)
    }

    @inlinable
    public mutating func clear<F: RawRepresentable>(_ fact: F)
    where F.RawValue == Int {
        clear(fact.rawValue)
    }

    @inlinable
    public func get<F: RawRepresentable>(_ fact: F) -> Bool?
    where F.RawValue == Int {
        get(fact.rawValue)
    }
}
