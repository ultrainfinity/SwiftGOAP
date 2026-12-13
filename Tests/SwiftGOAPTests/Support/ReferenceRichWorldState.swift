@testable import SwiftGOAP

// The dictionary-backed world state the library shipped before its
// `RichWorldState` was rebuilt on a fixed schema, kept here as the meaning
// the new one has to keep. Tests run the same problem on both and require
// the same answers; see `RichDifferentialTests`.
//
// The state's own logic is what the library had, line for line. What it
// leaned on in the library — how a condition matches a value, what two
// equal values are, how a value is hashed — is written out again below, so
// that this file takes nothing from the library but the cases of
// `StateValue`, `StateCondition` and `StateEffect`. A rewrite that changes
// what `matches` answers must not change what the reference answers with it.
//
// Nothing here is to be improved. If the two disagree, this one is right
// unless the changelog says the difference is meant.

/// What values and conditions meant, independently of the library's code.
enum ReferenceSemantics {
    /// Numeric view of a value, if it has one.
    static func numeric(_ value: StateValue) -> Double? {
        switch value {
        case .integer(let i): return Double(i)
        case .real(let d): return d
        case .bool, .text: return nil
        }
    }

    /// Two values as a state compares them: the same case holding the same
    /// thing. An integer and a real are never the same value, whatever they
    /// hold; a real compares as a `Double` does, so `-0.0` is `0.0` and NaN
    /// is not itself; text compares as `String` does.
    static func same(_ lhs: StateValue, _ rhs: StateValue) -> Bool {
        switch (lhs, rhs) {
        case (.bool(let a), .bool(let b)): return a == b
        case (.integer(let a), .integer(let b)): return a == b
        case (.real(let a), .real(let b)): return a == b
        case (.text(let a), .text(let b)): return a == b
        default: return false
        }
    }

    static func hash(_ value: StateValue, into hasher: inout Hasher) {
        switch value {
        case .bool(let b): hasher.combine(0); hasher.combine(b)
        case .integer(let i): hasher.combine(1); hasher.combine(i)
        case .real(let d): hasher.combine(2); hasher.combine(d)
        case .text(let s): hasher.combine(3); hasher.combine(s)
        }
    }

    /// Two values as a condition compares them: an integer and a real
    /// holding the same number are equal; otherwise as `same`.
    static func equal(_ lhs: StateValue, _ rhs: StateValue) -> Bool {
        switch (lhs, rhs) {
        case (.integer(let i), .real(let d)), (.real(let d), .integer(let i)):
            return Double(i) == d
        default:
            return same(lhs, rhs)
        }
    }

    /// Whether `value` matches `condition`.
    static func matches(_ condition: StateCondition, _ value: StateValue) -> Bool {
        switch condition {
        case .equals(let target): return equal(value, target)
        case .notEquals(let target): return !equal(value, target)
        case .greaterThan(let t):
            guard let n = numeric(value) else { return false }
            return n > t
        case .greaterThanOrEqual(let t):
            guard let n = numeric(value) else { return false }
            return n >= t
        case .lessThan(let t):
            guard let n = numeric(value) else { return false }
            return n < t
        case .lessThanOrEqual(let t):
            guard let n = numeric(value) else { return false }
            return n <= t
        }
    }

    /// Two conditions that say the same thing in the same words.
    static func same(_ lhs: StateCondition, _ rhs: StateCondition) -> Bool {
        switch (lhs, rhs) {
        case (.equals(let a), .equals(let b)), (.notEquals(let a), .notEquals(let b)):
            return same(a, b)
        case (.greaterThan(let a), .greaterThan(let b)),
             (.greaterThanOrEqual(let a), .greaterThanOrEqual(let b)),
             (.lessThan(let a), .lessThan(let b)),
             (.lessThanOrEqual(let a), .lessThanOrEqual(let b)):
            return a == b
        default:
            return false
        }
    }
}

/// A world state mapping fact names to typed values, in a dictionary.
struct ReferenceRichWorldState: PinnableWorldState, Sendable {
    typealias Conditions = [String: StateCondition]
    typealias Effects = [String: StateEffect]

    var values: [String: StateValue]

    init(_ values: [String: StateValue] = [:]) {
        self.values = values
    }

    static func == (lhs: ReferenceRichWorldState, rhs: ReferenceRichWorldState) -> Bool {
        guard lhs.values.count == rhs.values.count else { return false }
        for (key, value) in lhs.values {
            guard let other = rhs.values[key], ReferenceSemantics.same(value, other) else { return false }
        }
        return true
    }

    func hash(into hasher: inout Hasher) {
        // Whatever order the dictionary gives its facts in.
        var combined = 0
        for (key, value) in values {
            var entry = Hasher()
            entry.combine(key)
            ReferenceSemantics.hash(value, into: &entry)
            combined ^= entry.finalize()
        }
        hasher.combine(combined)
    }

    func satisfies(_ conditions: [String: StateCondition]) -> Bool {
        for (key, condition) in conditions {
            guard let value = values[key], ReferenceSemantics.matches(condition, value) else {
                return false
            }
        }
        return true
    }

    func applying(_ effects: [String: StateEffect]) -> ReferenceRichWorldState {
        var next = values
        for (key, effect) in effects {
            switch effect {
            case .set(let v):
                next[key] = v
            case .add(let delta):
                next[key] = Self.combine(key, current: next[key], delta: delta)
            case .subtract(let delta):
                next[key] = Self.combine(key, current: next[key], delta: -delta)
            }
        }
        return ReferenceRichWorldState(next)
    }

    /// Goal conditions for `effects`, read off this state — the state the
    /// effects produce. A `.set` fact must equal its value here. A fact that
    /// was added to must be at least its value here, and one that was
    /// subtracted from at most, so delivering more than the declared change
    /// still satisfies the goal. Traps if a named fact is missing — there is
    /// no value to pin it to.
    func conditions(pinning effects: [String: StateEffect]) -> [String: StateCondition] {
        var pinned: [String: StateCondition] = [:]
        for (key, effect) in effects {
            guard let value = values[key] else {
                preconditionFailure(
                    "ReferenceRichWorldState: cannot pin missing fact '\(key)'. " +
                    "Initialize it with .set before pinning an effect on it."
                )
            }
            switch (effect, ReferenceSemantics.numeric(value)) {
            case (.add(let delta), let reached?):
                pinned[key] = delta >= 0 ? .greaterThanOrEqual(reached) : .lessThanOrEqual(reached)
            case (.subtract(let delta), let reached?):
                pinned[key] = delta > 0 ? .lessThanOrEqual(reached) : .greaterThanOrEqual(reached)
            default:
                pinned[key] = .equals(value)
            }
        }
        return pinned
    }

    func heuristicDistance(to conditions: [String: StateCondition]) -> Int {
        var unsatisfied = 0
        for (key, condition) in conditions {
            if let value = values[key], ReferenceSemantics.matches(condition, value) { continue }
            unsatisfied += 1
        }
        return unsatisfied
    }

    /// Adds `delta` to a fact's numeric value, preserving `.integer` if the
    /// existing value was an integer, the delta is a whole number and the sum
    /// fits in an `Int`; otherwise the fact becomes `.real`. Traps if the fact
    /// is missing or non-numeric — silently overwriting a bool/text fact with
    /// a number would mask real action-modeling bugs.
    private static func combine(_ key: String, current: StateValue?, delta: Double) -> StateValue {
        switch current {
        case .integer(let i):
            if let whole = wholeNumber(delta) {
                let (sum, overflowed) = i.addingReportingOverflow(whole)
                if !overflowed { return .integer(sum) }
            }
            return .real(Double(i) + delta)
        case .real(let d):
            return .real(d + delta)
        case .bool, .text:
            preconditionFailure(
                "ReferenceRichWorldState: cannot apply numeric effect (.add/.subtract) to non-numeric fact '\(key)' (value: \(current!)). " +
                "Use .set to replace the value, or initialize '\(key)' as .integer/.real first."
            )
        case nil:
            preconditionFailure(
                "ReferenceRichWorldState: cannot apply numeric effect (.add/.subtract) to missing fact '\(key)'. " +
                "Initialize it with .set before applying .add or .subtract."
            )
        }
    }

    /// `value` as an `Int` when it is a whole number an `Int` can hold, and
    /// `nil` otherwise — a fraction, a magnitude out of range, infinity, NaN.
    static func wholeNumber(_ value: Double) -> Int? {
        // 2^(bitWidth - 1), the first magnitude an `Int` cannot hold, built
        // from an exactly representable half so it is right on 32-bit too.
        let limit = Double(Int.max / 2 + 1) * 2
        // False for NaN as well, which compares false with everything.
        guard value >= -limit, value < limit else { return nil }
        let whole = Int(value)
        return Double(whole) == value ? whole : nil
    }
}
