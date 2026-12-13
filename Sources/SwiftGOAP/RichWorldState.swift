/// A value held by a fact in a `RichWorldState`.
public enum StateValue: Hashable, Sendable {
    case bool(Bool)
    case integer(Int)
    case real(Double)
    case text(String)

    /// Numeric view of this value, if it has one.
    public var numeric: Double? {
        switch self {
        case .integer(let i): return Double(i)
        case .real(let d):    return d
        case .bool, .text:    return nil
        }
    }
}

/// A test against a single fact in a `RichWorldState`.
public enum StateCondition: Hashable, Sendable {
    case equals(StateValue)
    case notEquals(StateValue)
    case greaterThan(Double)
    case greaterThanOrEqual(Double)
    case lessThan(Double)
    case lessThanOrEqual(Double)

    /// Whether `value` matches this condition.
    public func matches(_ value: StateValue) -> Bool {
        switch self {
        case .equals(let target):    return Self.equal(value, target)
        case .notEquals(let target): return !Self.equal(value, target)
        case .greaterThan(let t):
            guard let n = value.numeric else { return false }
            return n > t
        case .greaterThanOrEqual(let t):
            guard let n = value.numeric else { return false }
            return n >= t
        case .lessThan(let t):
            guard let n = value.numeric else { return false }
            return n < t
        case .lessThanOrEqual(let t):
            guard let n = value.numeric else { return false }
            return n <= t
        }
    }

    /// Equality as conditions see it: an `.integer` and a `.real` holding the
    /// same number are equal, so a fact that drifts between the two numeric
    /// cases (`5` plus `1.0`, or a `6.0` literal against an integer `6`) still
    /// matches. Values of the same case compare exactly.
    private static func equal(_ lhs: StateValue, _ rhs: StateValue) -> Bool {
        switch (lhs, rhs) {
        case (.integer(let i), .real(let d)), (.real(let d), .integer(let i)):
            return Double(i) == d
        default:
            return lhs == rhs
        }
    }
}

/// A change to apply to a single fact in a `RichWorldState`.
public enum StateEffect: Hashable, Sendable {
    /// Replace the fact's value.
    case set(StateValue)
    /// Add a delta to a numeric fact. The fact must already exist with a
    /// numeric value (`.integer` or `.real`); applying `.add` to a missing or
    /// non-numeric fact triggers a runtime precondition failure. Use `.set`
    /// to initialize a fact before adding to it.
    case add(Double)
    /// Subtract a delta from a numeric fact. Same numeric requirement as
    /// `.add`.
    case subtract(Double)
}

/// A flexible world state mapping fact names to typed values.
///
/// Use this when your world has numeric quantities (health, ammo, distance) or
/// when the set of facts changes at runtime. For pure boolean worlds with a
/// fixed schema, `BooleanWorldState` is faster.
public struct RichWorldState: PinnableWorldState, Sendable {
    public typealias Conditions = [String: StateCondition]
    public typealias Effects = [String: StateEffect]

    public var values: [String: StateValue]

    public init(_ values: [String: StateValue] = [:]) {
        self.values = values
    }

    public func satisfies(_ conditions: [String: StateCondition]) -> Bool {
        for (key, condition) in conditions {
            guard let value = values[key], condition.matches(value) else {
                return false
            }
        }
        return true
    }

    public func applying(_ effects: [String: StateEffect]) -> RichWorldState {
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
        return RichWorldState(next)
    }

    /// Goal conditions for `effects`, read off this state — the state the
    /// effects produce. A `.set` fact must equal its value here. A fact that
    /// was added to must be at least its value here, and one that was
    /// subtracted from at most, so delivering more than the declared change
    /// still satisfies the goal. Traps if a named fact is missing — there is
    /// no value to pin it to.
    public func conditions(pinning effects: [String: StateEffect]) -> [String: StateCondition] {
        var pinned: [String: StateCondition] = [:]
        for (key, effect) in effects {
            guard let value = values[key] else {
                preconditionFailure(
                    "RichWorldState: cannot pin missing fact '\(key)'. " +
                    "Initialize it with .set before pinning an effect on it."
                )
            }
            switch (effect, value.numeric) {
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

    public func heuristicDistance(to conditions: [String: StateCondition]) -> Int {
        var unsatisfied = 0
        for (key, condition) in conditions {
            if let value = values[key], condition.matches(value) { continue }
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
                "RichWorldState: cannot apply numeric effect (.add/.subtract) to non-numeric fact '\(key)' (value: \(current!)). " +
                "Use .set to replace the value, or initialize '\(key)' as .integer/.real first."
            )
        case nil:
            preconditionFailure(
                "RichWorldState: cannot apply numeric effect (.add/.subtract) to missing fact '\(key)'. " +
                "Initialize it with .set before applying .add or .subtract."
            )
        }
    }

    /// `value` as an `Int` when it is a whole number an `Int` can hold, and
    /// `nil` otherwise — a fraction, a magnitude out of range, infinity, NaN.
    ///
    /// Written with comparisons and conversions only. `rounded()` and
    /// `Int(exactly:)` compile to calls into libm (`round`, `trunc`) on
    /// x86-64 Linux, and the package links nothing but the standard library:
    /// an executable that does not import Foundation would fail to link.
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

// MARK: - Convenience constructors

extension StateValue: ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByStringLiteral {
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .integer(value) }
    public init(floatLiteral value: Double) { self = .real(value) }
    public init(stringLiteral value: String) { self = .text(value) }
}
