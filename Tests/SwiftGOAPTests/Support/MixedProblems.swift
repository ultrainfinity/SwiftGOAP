@testable import SwiftGOAP

/// A planning problem over facts of declared kinds — yes-or-no, numeric,
/// text — stated once by fact number and built for whichever state type is
/// under test. The differential tests run the same problem on two state
/// types and require the same answers.
///
/// The facts come from one schema of `schemaSize` facts in which a fact's
/// number settles its kind, the way a state type with a fixed schema has it.
/// A problem is about a handful of them, scattered over the whole schema, so
/// that facts beyond the 64th and the 128th are as likely as the first ones.
struct MixedProblem {
    enum Kind {
        case bool, number, text
    }

    struct Step {
        var name: String
        var cost: Int
        var needs: [Int: StateCondition]
        var gives: [Int: StateEffect]
    }

    static let schemaSize = 192

    /// Half the schema is yes-or-no, a third numeric, the rest text.
    static func kind(of fact: Int) -> Kind {
        switch fact % 20 {
        case 0..<10: return .bool
        case 10..<17: return .number
        default: return .text
        }
    }

    /// The facts this problem mentions.
    var facts: [Int]
    /// Facts left out are unknown at the start.
    var start: [Int: StateValue]
    var goal: [Int: StateCondition]
    var steps: [Step]

    static func key(_ fact: Int) -> String { "f\(fact)" }

    static func keyed<Value>(_ facts: [Int: Value]) -> [String: Value] {
        Dictionary(uniqueKeysWithValues: facts.map { (key($0.key), $0.value) })
    }
}

// MARK: - Building a problem for a state type

extension MixedProblem {
    /// On the reference implementation.
    var reference: (start: ReferenceRichWorldState, goal: [String: StateCondition], actions: [BasicAction<ReferenceRichWorldState>]) {
        (
            ReferenceRichWorldState(Self.keyed(start)),
            Self.keyed(goal),
            steps.map {
                BasicAction(name: $0.name, cost: $0.cost, preconditions: Self.keyed($0.needs), effects: Self.keyed($0.gives))
            }
        )
    }

    /// On the library's state.
    var library: (
        start: RichWorldState<MixedFact>, goal: RichConditions<MixedFact>,
        actions: [BasicAction<RichWorldState<MixedFact>>]
    ) {
        (
            RichWorldState(Self.typed(start)),
            RichConditions(Self.typed(goal)),
            steps.map {
                BasicAction(
                    name: $0.name, cost: $0.cost,
                    preconditions: RichConditions(Self.typed($0.needs)), effects: RichEffects(Self.typed($0.gives))
                )
            }
        )
    }

    static func typed<Value>(_ facts: [Int: Value]) -> [MixedFact: Value] {
        Dictionary(uniqueKeysWithValues: facts.map { (MixedFact(rawValue: $0.key), $0.value) })
    }

    /// What a library state, or its conditions, holds, under the names the
    /// reference uses.
    static func named<Value>(_ facts: [MixedFact: Value]) -> [String: Value] {
        Dictionary(uniqueKeysWithValues: facts.map { (key($0.key.rawValue), $0.value) })
    }
}

/// The schema as the library has it: a fact type of `schemaSize` facts, a
/// fact's number settling its kind.
struct MixedFact: RichFact {
    let rawValue: Int

    var factIndex: Int { rawValue }
    var kind: FactKind {
        switch MixedProblem.kind(of: rawValue) {
        case .bool: return .bool
        case .number: return .number
        case .text: return .text
        }
    }

    static var allCases: [MixedFact] { (0..<MixedProblem.schemaSize).map(MixedFact.init) }
    static let schema = RichSchema<MixedFact>()
}

// MARK: - Drawing problems at random

extension MixedProblem {
    /// Numbers are small, of either sign, and step by halves, so states
    /// recur and most searches end; a few are reals from the start, so the
    /// integer and the real case both get met, and effects move a fact
    /// between them.
    private static func number<G: RandomNumberGenerator>(_ generator: inout G) -> StateValue {
        Int.random(in: 0..<4, using: &generator) == 0
            ? .real(half(&generator))
            : .integer(Int.random(in: -2...4, using: &generator))
    }

    /// A multiple of a half between -2 and 4.
    private static func half<G: RandomNumberGenerator>(_ generator: inout G) -> Double {
        Double(Int.random(in: -4...8, using: &generator)) / 2
    }

    /// Words chosen to tell a real comparison of strings from a lazy one:
    /// two that share their first letters and length, an empty one, one too
    /// long to be stored inline, and two spellings of the same letter that
    /// are equal as strings and differ in every byte.
    static let words = [
        "ash", "ask", "birch", "cedar", "", "\u{E9}", "e\u{301}", "a name longer than fifteen bytes",
    ]

    private static func word<G: RandomNumberGenerator>(_ generator: inout G) -> String {
        // The first four three times out of four, so that equal texts are
        // still met often enough for a plan to turn on them.
        Int.random(in: 0..<4, using: &generator) > 0
            ? words[Int.random(in: 0..<4, using: &generator)]
            : words[Int.random(in: 4..<words.count, using: &generator)]
    }

    static func value<G: RandomNumberGenerator>(of kind: Kind, _ generator: inout G) -> StateValue {
        switch kind {
        case .bool: return .bool(Bool.random(using: &generator))
        case .number: return number(&generator)
        case .text: return .text(word(&generator))
        }
    }

    static func condition<G: RandomNumberGenerator>(on kind: Kind, _ generator: inout G) -> StateCondition {
        switch kind {
        case .bool, .text:
            let target = value(of: kind, &generator)
            return Bool.random(using: &generator) ? .equals(target) : .notEquals(target)
        case .number:
            let threshold = half(&generator)
            switch Int.random(in: 0..<6, using: &generator) {
            case 0: return .equals(number(&generator))
            case 1: return .notEquals(number(&generator))
            case 2: return .greaterThan(threshold)
            case 3: return .greaterThanOrEqual(threshold)
            case 4: return .lessThan(threshold)
            default: return .lessThanOrEqual(threshold)
            }
        }
    }

    /// `additive` says whether the fact may be added to: one that may be
    /// unknown when the effect is applied may only be set.
    static func effect<G: RandomNumberGenerator>(on kind: Kind, additive: Bool, _ generator: inout G) -> StateEffect {
        switch kind {
        case .bool, .text:
            return .set(value(of: kind, &generator))
        case .number:
            let delta = [0.5, 1, 1, 2, -1, -0.5].randomElement(using: &generator)!
            switch additive ? Int.random(in: 0..<3, using: &generator) : 0 {
            case 0: return .set(number(&generator))
            case 1: return .add(delta)
            default: return .subtract(delta)
            }
        }
    }

    /// `count` different members of `pool`, or all of it if it is smaller,
    /// in the order drawn.
    static func some<G: RandomNumberGenerator>(_ count: Int, of pool: [Int], _ generator: inout G) -> [Int] {
        var chosen: [Int] = []
        while chosen.count < Swift.min(count, pool.count) {
            let fact = pool[Int.random(in: 0..<pool.count, using: &generator)]
            if !chosen.contains(fact) { chosen.append(fact) }
        }
        return chosen
    }

    /// A problem drawn from `generator`. A fifth of the facts are unknown at
    /// the start, numeric ones included; a numeric fact that starts unknown
    /// is only ever set, since adding to an unknown fact stops the program.
    static func random<G: RandomNumberGenerator>(_ generator: inout G) -> MixedProblem {
        let facts = some(Int.random(in: 4...9, using: &generator), of: Array(0..<schemaSize), &generator)

        var start: [Int: StateValue] = [:]
        for fact in facts where Int.random(in: 0..<5, using: &generator) > 0 {
            start[fact] = value(of: kind(of: fact), &generator)
        }

        func conditions(_ count: Int, _ generator: inout G) -> [Int: StateCondition] {
            var made: [Int: StateCondition] = [:]
            for fact in some(count, of: facts, &generator) { made[fact] = condition(on: kind(of: fact), &generator) }
            return made
        }

        let steps: [Step] = (0..<Int.random(in: 5...12, using: &generator)).map { index in
            let needs = conditions(Int.random(in: 0...2, using: &generator), &generator)
            var gives: [Int: StateEffect] = [:]
            for fact in some(Int.random(in: 1...2, using: &generator), of: facts, &generator) {
                gives[fact] = effect(on: kind(of: fact), additive: start[fact] != nil, &generator)
            }
            return Step(name: "a\(index)", cost: Int.random(in: 1...3, using: &generator), needs: needs, gives: gives)
        }
        let goal = conditions(Int.random(in: 1...3, using: &generator), &generator)
        return MixedProblem(facts: facts, start: start, goal: goal, steps: steps)
    }
}

// MARK: - Comparing what two state types answered

/// A value compared the way the reference compares values, and not by the
/// library's own `==`, which is one of the things under test.
struct Exact: Equatable, CustomStringConvertible {
    let value: StateValue

    static func == (lhs: Exact, rhs: Exact) -> Bool { ReferenceSemantics.same(lhs.value, rhs.value) }
    var description: String { "\(value)" }
}

/// A condition compared the same way.
struct ExactCondition: Equatable, CustomStringConvertible {
    let condition: StateCondition

    static func == (lhs: ExactCondition, rhs: ExactCondition) -> Bool {
        ReferenceSemantics.same(lhs.condition, rhs.condition)
    }
    var description: String { "\(condition)" }
}

func exact(_ values: [String: StateValue]) -> [String: Exact] { values.mapValues(Exact.init) }
func exact(_ conditions: [String: StateCondition]) -> [String: ExactCondition] {
    conditions.mapValues(ExactCondition.init)
}
