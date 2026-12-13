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
    /// Add a delta to a numeric fact. The fact has to hold a number when
    /// the effect is applied: adding to an unknown fact stops the program,
    /// so give it a value with `.set` first. `.add` on a fact that is not
    /// numeric stops the program earlier, when the effects are made.
    case add(Double)
    /// Subtract a delta from a numeric fact. Same numeric requirement as
    /// `.add`.
    case subtract(Double)
}

// MARK: - Literals and short names

extension StateValue: ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByStringLiteral {
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .integer(value) }
    public init(floatLiteral value: Double) { self = .real(value) }
    public init(stringLiteral value: String) { self = .text(value) }
}

// A condition written as a bare value means "equals that value", so the
// conditions of an action read `[.docked: true, .credits: .atLeast(100)]`.
extension StateCondition: ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByStringLiteral {
    public init(booleanLiteral value: Bool) { self = .equals(.bool(value)) }
    public init(integerLiteral value: Int) { self = .equals(.integer(value)) }
    public init(floatLiteral value: Double) { self = .equals(.real(value)) }
    public init(stringLiteral value: String) { self = .equals(.text(value)) }

    /// `.greaterThanOrEqual`, under the name a threshold is usually given.
    public static func atLeast(_ threshold: Double) -> StateCondition { .greaterThanOrEqual(threshold) }
    /// `.lessThanOrEqual`, under the name a ceiling is usually given.
    public static func atMost(_ threshold: Double) -> StateCondition { .lessThanOrEqual(threshold) }
}

// An effect written as a bare value means "set to that value".
extension StateEffect: ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByStringLiteral {
    public init(booleanLiteral value: Bool) { self = .set(.bool(value)) }
    public init(integerLiteral value: Int) { self = .set(.integer(value)) }
    public init(floatLiteral value: Double) { self = .set(.real(value)) }
    public init(stringLiteral value: String) { self = .set(.text(value)) }
}

// MARK: - Numbers as words

extension StateValue {
    /// `value` as an `Int` when it is a whole number an `Int` can hold, and
    /// `nil` otherwise — a fraction, a magnitude out of range, infinity, NaN.
    ///
    /// Written with comparisons and conversions only. `rounded()` and
    /// `Int(exactly:)` compile to calls into libm (`round`, `trunc`) on
    /// x86-64 Linux, and the package links nothing but the standard library:
    /// an executable that does not import Foundation would fail to link.
    @inlinable
    static func wholeNumber(_ value: Double) -> Int? {
        // 2^(bitWidth - 1), the first magnitude an `Int` cannot hold, built
        // from an exactly representable half so it is right on 32-bit too.
        let limit = Double(Int.max / 2 + 1) * 2
        // False for NaN as well, which compares false with everything.
        guard value >= -limit, value < limit else { return nil }
        let whole = Int(value)
        return Double(whole) == value ? whole : nil
    }

    /// The bit pattern a real is stored under. Every real that compares
    /// equal to another gets the same pattern as it — `-0.0` that of `0.0` —
    /// and every NaN gets one pattern, so that words can be compared in
    /// place of the numbers.
    @inlinable
    static func canonical(_ value: Double) -> UInt64 {
        if value != value { return Double.nan.bitPattern }
        return value == 0 ? 0 : value.bitPattern
    }

    /// A word that is the same for two strings whenever they are equal, and
    /// almost never the same otherwise. Equal as `String` has it: two
    /// spellings of one letter are equal strings with different bytes, so a
    /// word made from the bytes would tell them apart, and this must not.
    /// It is the string's own hash, which differs from one run of a program
    /// to the next; nothing but the layout of hash tables depends on it.
    @inlinable
    static func fingerprint(_ string: String) -> UInt64 {
        UInt64(bitPattern: Int64(string.hashValue))
    }
}
