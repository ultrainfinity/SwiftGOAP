/// What a fact of a `RichWorldState` holds.
public enum FactKind: Hashable, Sendable {
    /// Yes or no.
    case bool
    /// A number: an integer or a real. A numeric fact can hold either and
    /// move between them — `5` plus `1.5` is `6.5` — so there is one kind
    /// for both, not two.
    case number
    /// A string.
    case text
}

/// The facts a `RichWorldState` is made of: a closed list, each of a known
/// kind.
///
/// Declare an enum backed by `Int`, say what kind each fact is, and add one
/// line for the schema:
///
/// ```swift
/// enum Ship: Int, RichFact {
///     case docked, hasCargo, credits, fuel, location
///
///     var kind: FactKind {
///         switch self {
///         case .docked, .hasCargo: return .bool
///         case .credits, .fuel:    return .number
///         case .location:          return .text
///         }
///     }
///
///     static let schema = RichSchema<Ship>()
/// }
/// ```
///
/// The `switch` is exhaustive, so a fact added later without a kind does not
/// compile. `schema` has to be a `static let`: it is where the layout of the
/// state is worked out, once. A computed property — `static var schema:
/// RichSchema<Ship> { RichSchema() }` — compiles and gives the same answers,
/// and works the layout out again on every use; a debug build stops with a
/// message when conditions or effects are made over such a type.
///
/// An enum is the usual choice and not the only one. Any type will do that
/// can list its values and number them `0..<count` — a struct wrapping an
/// index, for facts read from a data file at launch. Such a type has to list
/// the same facts, of the same kinds, from the first use of `schema` on: the
/// layout is worked out once and states are read by it from then on.
public protocol RichFact: CaseIterable, Hashable, Sendable {
    /// The fact's number: `0..<allCases.count`, each used once. For an enum
    /// backed by `Int` without explicit raw values this is its `rawValue`,
    /// and need not be written.
    var factIndex: Int { get }

    /// What the fact holds.
    var kind: FactKind { get }

    /// The layout of a state over these facts. Declare it as
    /// `static let schema = RichSchema<Self>()`.
    static var schema: RichSchema<Self> { get }
}

extension RichFact where Self: RawRepresentable, RawValue == Int {
    @inlinable public var factIndex: Int { rawValue }
}

/// Where each fact of a `RichFact` type lives in a `RichWorldState`.
///
/// There is one per fact type, held by the type itself in a `static let`; see
/// `RichFact`. Nothing in it is of interest to a caller: it exists because a
/// library with no locks has nowhere of its own to keep a table per type.
///
/// **Layout.** Facts are laid out booleans first, then numbers, then text,
/// each group in the order of `factIndex`; a fact's place in that order is
/// its *dense index*. Every fact has one bit in each of two bit planes at its
/// dense index: `known`, and `truth` — the value of a boolean fact, or
/// "holds a real, not an integer" for a numeric one. The first 64 dense
/// facts have their two plane words inside the state itself. The planes of
/// the rest, and one word of value for every numeric and text fact, are in
/// storage the state refers to and shares with its copies. Booleans come
/// first so that as many of them as possible are among the first 64: a state
/// changed only there is copied without touching that storage.
public struct RichSchema<Fact: RichFact>: Sendable {
    /// Where one fact lives.
    @usableFromInline
    struct Place: Sendable {
        @usableFromInline let kind: FactKind
        /// The fact's position in the bit planes.
        @usableFromInline let dense: Int
        /// Index in the state's storage of the `known` word of the fact's
        /// plane (its `truth` word follows), or -1 where the planes are the
        /// state's own two words.
        @usableFromInline let plane: Int
        /// The fact's bit within its plane words.
        @usableFromInline let bit: UInt64
        /// Index in the state's array of the fact's value word; -1 for a
        /// boolean fact, which has none.
        @usableFromInline let slot: Int
        /// Index among the state's strings; -1 unless the fact is text.
        @usableFromInline let text: Int

        @usableFromInline
        init(kind: FactKind, dense: Int, plane: Int, bit: UInt64, slot: Int, text: Int) {
            self.kind = kind
            self.dense = dense
            self.plane = plane
            self.bit = bit
            self.slot = slot
            self.text = text
        }
    }

    /// By `factIndex`.
    @usableFromInline let places: [Place]
    /// By dense index.
    @usableFromInline let ordered: [Fact]
    /// Words in the state's array: the planes beyond the first, then the
    /// value words.
    @usableFromInline let restCount: Int
    /// Strings a state holds.
    @usableFromInline let textCount: Int
    /// Where the value words begin in the state's array, after the planes.
    @usableFromInline let slotBase: Int
    /// How many of the facts are boolean. They come first in dense order.
    @usableFromInline let boolCount: Int
    /// The numeric and text facts, in the order of their value words.
    @usableFromInline let valuePlaces: [Place]
    /// What a state with nothing known refers to: storage of `restCount`
    /// zeros and as many empty strings as there are text facts, shared by
    /// every such state until it is written to. Empty where the two words a
    /// state carries are all there is.
    @usableFromInline let emptyStorage: RichStorage

    /// Works out the layout for `Fact`. Stops the program if the facts are
    /// not numbered `0..<count`, each number once.
    public init() {
        let all = Array(Fact.allCases)
        var byIndex = [Fact?](repeating: nil, count: all.count)
        for fact in all {
            let index = fact.factIndex
            precondition(
                index >= 0 && index < all.count && byIndex[index] == nil,
                "RichSchema: \(Fact.self) has to number its \(all.count) facts 0..<\(all.count), each once; "
                    + "\(fact) has factIndex \(index)"
            )
            byIndex[index] = fact
        }

        let ordered = all.filter { $0.kind == .bool }.sorted { $0.factIndex < $1.factIndex }
            + all.filter { $0.kind == .number }.sorted { $0.factIndex < $1.factIndex }
            + all.filter { $0.kind == .text }.sorted { $0.factIndex < $1.factIndex }
        let planeWords = Swift.max(1, (all.count + 63) / 64)
        let slotBase = 2 * (planeWords - 1)

        var places = [Place?](repeating: nil, count: all.count)
        var slots = 0
        var texts = 0
        for (dense, fact) in ordered.enumerated() {
            let word = dense / 64
            let kind = fact.kind
            places[fact.factIndex] = Place(
                kind: kind,
                dense: dense,
                plane: word == 0 ? -1 : 2 * (word - 1),
                bit: 1 << UInt64(dense % 64),
                slot: kind == .bool ? -1 : slotBase + slots,
                text: kind == .text ? texts : -1
            )
            if kind != .bool { slots += 1 }
            if kind == .text { texts += 1 }
        }

        self.places = places.map { $0! }
        self.ordered = ordered
        self.slotBase = slotBase
        self.boolCount = all.filter { $0.kind == .bool }.count
        self.valuePlaces = ordered.filter { $0.kind != .bool }.map { places[$0.factIndex]! }
        self.restCount = slotBase + slots
        self.textCount = texts
        var hash: UInt64 = 0
        for position in 0..<(slotBase + slots) { hash &+= RichSchema.mix(position, 0) }
        self.emptyStorage = RichStorage(
            zeros: slotBase + slots, hash: hash, texts: Array(repeating: "", count: texts)
        )
    }

    @inlinable
    func place(of fact: Fact) -> Place { places[fact.factIndex] }

    /// Whether `Fact.schema` is one schema, made once, and not a computed
    /// property that makes another on every use: two schemas made apart do
    /// not share a table.
    @usableFromInline
    static var isMadeOnce: Bool {
        let one = Fact.schema
        let other = Fact.schema
        return one.places.withUnsafeBufferPointer { first in
            other.places.withUnsafeBufferPointer { first.baseAddress == $0.baseAddress }
        }
    }

    @usableFromInline
    static var madeAgainMessage: String {
        "\(Fact.self).schema is made again on every use. Declare it as a stored property: "
            + "static let schema = RichSchema<\(Fact.self)>()"
    }

    /// What one word of a state's array adds to the state's hash. The sum
    /// of these over the array is kept by the state and corrected word by
    /// word as effects change it, so hashing a state never walks the array.
    @inlinable
    static func mix(_ position: Int, _ word: UInt64) -> UInt64 {
        var x = word ^ (UInt64(truncatingIfNeeded: position) &+ 1) &* 0x9E37_79B9_7F4A_7C15
        x ^= x >> 32
        x &*= 0xD6E8_FEB8_6659_FD93
        x ^= x >> 32
        x &*= 0xD6E8_FEB8_6659_FD93
        x ^= x >> 32
        return x
    }
}
