// What the facts of a `RichWorldState` could come to hold, for the check a
// planner makes before it searches: see `WorldState.reachability(with:)`.

extension RichWorldState {
    /// For each fact, everything it could come to hold through a list of
    /// actions, each fact taken by itself and nothing ever taken away.
    ///
    /// - A boolean fact: whether it could be true, and whether false.
    /// - A number: whether it could be known, and the range from the least
    ///   value it is ever set to up to the greatest. An action that adds to
    ///   it opens the range upwards without limit, one that subtracts opens
    ///   it downwards, however much is added and however often.
    /// - A text: whether it could be known, and up to four values it could
    ///   have; with a fifth it could be anything.
    ///
    /// It is meant to hold everything the truth allows, and holds more in
    /// many cases: a number between two values it is set to counts as
    /// possible, and so does every sum past the first addition.
    public struct Reachability: Sendable {
        /// The schema's first 64 facts. A boolean fact's bit in `may0` says
        /// it could be true, in `mayNot0` that it could be false; any other
        /// fact's bit in `may0` says it could be known.
        @usableFromInline var may0: UInt64
        @usableFromInline var mayNot0: UInt64
        /// Everything beyond the two words, which a schema of up to 64 boolean
        /// facts has none of — and then this is `nil`, and making, copying
        /// and letting go of a reachability touches nothing but plain words.
        @usableFromInline var rest: Rest?

        @usableFromInline
        struct Rest: Sendable {
            /// The same two words for every further 64 facts, at the places
            /// the state's own array has its planes.
            @usableFromInline var planes: [UInt64]
            /// Two for each value word: the least and the greatest a number
            /// could be. Least above greatest: nothing yet.
            @usableFromInline var bounds: [Double]
            /// Five for each text fact: how many values are held — five
            /// standing for "anything" — and four fingerprints.
            @usableFromInline var texts: [UInt64]
            /// For each text fact, the first value held, as a string. Two
            /// strings can share a fingerprint, and whether a fact with one
            /// value could differ from a string is settled by the strings.
            @usableFromInline var firstTexts: [String]

            @inlinable
            init(planes: [UInt64], bounds: [Double], texts: [UInt64]) {
                self.planes = planes
                self.bounds = bounds
                self.texts = texts
                self.firstTexts = Array(repeating: "", count: texts.count / 5)
            }
        }

        /// Whether an addition was left out since this was last set to
        /// `false`, its fact not being one that could be known yet.
        @usableFromInline var deferred: Bool
        /// Whether anything outside the first two words was added since this
        /// was last set to `false`.
        @usableFromInline var grew: Bool
        /// Where the value words begin in a state's array: `RichSchema.slotBase`.
        @usableFromInline let slotBase: Int

        @inlinable
        init(may0: UInt64, mayNot0: UInt64, planes: [UInt64], bounds: [Double], texts: [UInt64], slotBase: Int) {
            self.may0 = may0
            self.mayNot0 = mayNot0
            self.rest = planes.isEmpty && bounds.isEmpty && texts.isEmpty
                ? nil : Rest(planes: planes, bounds: bounds, texts: texts)
            self.deferred = false
            self.grew = false
            self.slotBase = slotBase
        }

        // MARK: Reading

        @inlinable
        func may(_ plane: Int) -> UInt64 { plane < 0 ? may0 : rest!.planes[plane] }

        @inlinable
        func mayNot(_ plane: Int) -> UInt64 { plane < 0 ? mayNot0 : rest!.planes[plane + 1] }

        /// Whether a number within the bounds of value word `slot` could
        /// pass `test`.
        @inlinable
        func numberMayPass(_ test: RichTest, slot: Int) -> Bool {
            let least = rest!.bounds[2 * slot]
            let greatest = rest!.bounds[2 * slot + 1]
            switch test.code {
            case .equalsInteger, .notEqualsInteger, .equalsReal, .notEqualsReal:
                let isInteger = test.code == .equalsInteger || test.code == .notEqualsInteger
                let target = isInteger ? Double(Int(Int64(bitPattern: test.operand))) : Double(bitPattern: test.operand)
                if test.code == .equalsInteger || test.code == .equalsReal {
                    // A step either side, for an integer too large to be
                    // exact as a `Double`.
                    return target.nextUp >= least && target.nextDown <= greatest
                }
                // Only a number that is that one value, exactly, cannot differ from it.
                return !(least == greatest && least == target && target.magnitude < 9_007_199_254_740_992)
            case .greaterThan: return greatest > Double(bitPattern: test.operand)
            case .greaterThanOrEqual: return greatest >= Double(bitPattern: test.operand)
            case .lessThan: return least < Double(bitPattern: test.operand)
            case .lessThanOrEqual: return least <= Double(bitPattern: test.operand)
            case .flags, .textEquals, .textNotEquals: return true
            }
        }

        /// Whether text fact `text` could equal `string`, whose fingerprint
        /// is `fingerprint` (`wanted`), or differ from it.
        @inlinable
        func textMayPass(_ fingerprint: UInt64, _ string: String, text: Int, wanted: Bool) -> Bool {
            let count = Int(rest!.texts[5 * text])
            if count > 4 { return true }
            if wanted {
                // Equal strings have equal fingerprints.
                for held in 0..<count where rest!.texts[5 * text + 1 + held] == fingerprint { return true }
                return false
            }
            // Two values are two strings, and `string` is at most one of them.
            if count != 1 { return count > 1 }
            // One value: it differs if its fingerprint does, and if not, the
            // strings say.
            return rest!.texts[5 * text + 1] != fingerprint || rest!.firstTexts[text] != string
        }

        // MARK: Widening

        @inlinable
        mutating func allow(_ may: UInt64, not mayNot: UInt64, plane: Int) {
            if plane < 0 {
                may0 |= may
                mayNot0 |= mayNot
            } else {
                if may & ~rest!.planes[plane] != 0 || mayNot & ~rest!.planes[plane + 1] != 0 { grew = true }
                rest!.planes[plane] |= may
                rest!.planes[plane + 1] |= mayNot
            }
        }

        /// Lets value word `slot` be anything from `least` to `greatest` as
        /// well.
        @inlinable
        mutating func allow(from least: Double, to greatest: Double, slot: Int) {
            // A value that is not a number compares with nothing: anything goes.
            let low = least.isNaN || greatest.isNaN ? -Double.infinity : least
            let high = least.isNaN || greatest.isNaN ? Double.infinity : greatest
            if low < rest!.bounds[2 * slot] {
                rest!.bounds[2 * slot] = low
                grew = true
            }
            if high > rest!.bounds[2 * slot + 1] {
                rest!.bounds[2 * slot + 1] = high
                grew = true
            }
        }

        @inlinable
        mutating func allow(integer: Int, slot: Int) {
            let value = Double(integer)
            if value.magnitude < 9_007_199_254_740_992 {
                allow(from: value, to: value, slot: slot)
            } else {
                // Not exact as a `Double`: a step either side covers it.
                allow(from: value.nextDown, to: value.nextUp, slot: slot)
            }
        }

        @inlinable
        mutating func allow(fingerprint: UInt64, _ string: String, text: Int) {
            let count = Int(rest!.texts[5 * text])
            if count > 4 { return }
            if count == 0 {
                rest!.firstTexts[text] = string
            } else if count == 1 {
                // The same value only if the strings are the same.
                if rest!.texts[5 * text + 1] == fingerprint && rest!.firstTexts[text] == string { return }
            } else {
                for held in 0..<count where rest!.texts[5 * text + 1 + held] == fingerprint { return }
            }
            if count < 4 { rest!.texts[5 * text + 1 + count] = fingerprint }
            rest!.texts[5 * text] = UInt64(count + 1)
            grew = true
        }

        /// Adds what the effects beyond the first two half-words could make of
        /// the facts.
        @inlinable
        mutating func absorb(_ more: RichEffects<Fact>.More) {
            for index in more.ops.indices {
                let op = more.ops[index]
                let plane = Int(op.plane)
                switch op.code {
                case .flags:
                    allow(op.operand, not: op.bit & ~op.operand, plane: plane)
                case .setInteger:
                    allow(op.bit, not: 0, plane: plane)
                    allow(integer: Int(Int64(bitPattern: op.operand)), slot: Int(op.slot) - slotBase)
                case .setReal:
                    allow(op.bit, not: 0, plane: plane)
                    let value = Double(bitPattern: op.operand)
                    allow(from: value, to: value, slot: Int(op.slot) - slotBase)
                case .add:
                    // Adding to a fact that is unknown stops the program, so
                    // an action that really applies finds it known — and by
                    // then it could be known here. It may yet come to be, by
                    // an action further down the list: this one is owed
                    // another look.
                    guard may(plane) & op.bit != 0 else {
                        deferred = true
                        continue
                    }
                    let slot = Int(op.slot) - slotBase
                    let amount = Double(bitPattern: op.operand)
                    if amount > 0, amount.isFinite {
                        allow(from: rest!.bounds[2 * slot], to: .infinity, slot: slot)
                    } else if amount < 0, amount.isFinite {
                        allow(from: -.infinity, to: rest!.bounds[2 * slot + 1], slot: slot)
                    } else if amount != 0 {
                        // An infinite amount, or one that is not a number,
                        // can leave something that is not a number.
                        allow(from: -.infinity, to: .infinity, slot: slot)
                    }
                case .setText:
                    allow(op.bit, not: 0, plane: plane)
                    allow(fingerprint: op.operand, more.strings[Int(op.string)], text: Int(op.text))
                }
            }
        }

        /// Whether `conditions` could hold of some state within this.
        @inlinable
        func admits(_ conditions: borrowing RichConditions<Fact>) -> Bool {
            let care = UInt64(conditions.care0)
            let bits = UInt64(conditions.bits0)
            guard bits & ~may0 == 0, (care & ~bits) & ~mayNot0 == 0 else { return false }
            if conditions.more == nil { return true }
            return admits(conditions.more.unsafelyUnwrapped)
        }

        @inlinable
        func admits(_ more: RichConditions<Fact>.More) -> Bool {
            for index in more.tests.indices {
                let test = more.tests[index]
                let plane = Int(test.plane)
                switch test.code {
                case .flags:
                    if test.operand & ~may(plane) != 0 || (test.bit & ~test.operand) & ~mayNot(plane) != 0 {
                        return false
                    }
                case .textEquals, .textNotEquals:
                    // A fact that is unknown passes no test.
                    guard may(plane) & test.bit != 0 else { return false }
                    if !textMayPass(
                        test.operand, more.strings[Int(test.string)], text: Int(test.text),
                        wanted: test.code == .textEquals
                    ) {
                        return false
                    }
                default:
                    guard may(plane) & test.bit != 0 else { return false }
                    if !numberMayPass(test, slot: Int(test.slot) - slotBase) { return false }
                }
            }
            return true
        }
    }

    /// The facts as they are here, and then whatever the effects of an
    /// action make of them, for every action whose preconditions could hold
    /// of what has been gathered so far — until a pass over the actions adds
    /// nothing. One pass, if no action had to be passed over in it.
    @inlinable
    public func reachability<Action: GOAPAction>(
        with actions: [Action]
    ) -> Reachability? where Action.State == RichWorldState {
        let schema = Fact.schema
        let places = schema.valuePlaces

        // A boolean fact could be what it is; any other fact, if known,
        // could be known. The boolean facts come first.
        func planeWords(known: UInt64, truth: UInt64, word: Int) -> (may: UInt64, mayNot: UInt64) {
            let bools = schema.boolCount - 64 * word
            let boolean: UInt64 = bools >= 64 ? .max : bools <= 0 ? 0 : (1 << UInt64(bools)) - 1
            return ((known & truth & boolean) | (known & ~boolean), known & ~truth & boolean)
        }

        let first = planeWords(known: known0, truth: truth0, word: 0)
        // Nothing is made for a schema of up to 64 boolean facts, which has
        // nothing beyond the two words.
        var planes: [UInt64] = []
        if schema.slotBase > 0 {
            planes = [UInt64](repeating: 0, count: schema.slotBase)
            var plane = 0
            while plane < schema.slotBase {
                let words = planeWords(known: storage[plane], truth: storage[plane + 1], word: plane / 2 + 1)
                planes[plane] = words.may
                planes[plane + 1] = words.mayNot
                plane += 2
            }
        }
        var bounds: [Double] = []
        if !places.isEmpty {
            bounds = [Double](repeating: 0, count: 2 * places.count)
            var slot = 0
            while slot < places.count {
                bounds[2 * slot] = .infinity
                bounds[2 * slot + 1] = -.infinity
                slot += 1
            }
        }
        var reachability = Reachability(
            may0: first.may, mayNot0: first.mayNot, planes: planes, bounds: bounds,
            texts: schema.textCount > 0 ? [UInt64](repeating: 0, count: 5 * schema.textCount) : [],
            slotBase: schema.slotBase
        )

        for (slot, place) in places.enumerated() {
            let known = place.plane < 0 ? known0 : storage[place.plane]
            guard known & place.bit != 0 else { continue }
            let word = storage[place.slot]
            if place.kind == .text {
                reachability.allow(fingerprint: word, storage.texts[place.text], text: place.text)
            } else if (place.plane < 0 ? truth0 : storage[place.plane + 1]) & place.bit != 0 {
                let value = Double(bitPattern: word)
                reachability.allow(from: value, to: value, slot: slot)
            } else {
                reachability.allow(integer: Int(Int64(bitPattern: word)), slot: slot)
            }
        }

        // Once through. If every action could apply, there is nothing to
        // wait for: that is the usual case, and it is one pass.
        // The two words nearly every condition and effect is about are kept
        // in hand; the rest is asked only for an action that has more.
        var may0 = reachability.may0
        var mayNot0 = reachability.mayNot0
        var firstPass = true
        var waiting = true
        while waiting {
            let wasMay = may0
            let wasMayNot = mayNot0
            var passedOver = false
            reachability.grew = false
            reachability.deferred = false
            for index in actions.indices {
                let care = UInt64(actions[index].preconditions.care0)
                let bits = UInt64(actions[index].preconditions.bits0)
                guard bits & ~may0 == 0, (care & ~bits) & ~mayNot0 == 0 else {
                    passedOver = true
                    continue
                }
                if actions[index].preconditions.more != nil {
                    reachability.may0 = may0
                    reachability.mayNot0 = mayNot0
                    guard reachability.admits(actions[index].preconditions.more.unsafelyUnwrapped) else {
                        passedOver = true
                        continue
                    }
                }
                let gives = UInt64(actions[index].effects.bits0)
                may0 |= gives
                mayNot0 |= UInt64(actions[index].effects.care0) & ~gives
                if actions[index].effects.more != nil {
                    reachability.may0 = may0
                    reachability.mayNot0 = mayNot0
                    reachability.absorb(actions[index].effects.more.unsafelyUnwrapped)
                    may0 = reachability.may0
                    mayNot0 = reachability.mayNot0
                }
            }
            // Once through is all, if nothing had to be passed over: the
            // usual case. Otherwise again, for as long as a pass adds
            // something.
            waiting = (passedOver || reachability.deferred)
                && (firstPass || reachability.grew || may0 != wasMay || mayNot0 != wasMayNot)
            firstPass = false
        }
        reachability.may0 = may0
        reachability.mayNot0 = mayNot0
        return reachability
    }

    /// Whether each condition could be met by something its fact could
    /// come to hold. Each fact is asked about by itself, so `true`
    /// promises nothing.
    @inlinable
    public static func mayHold(_ conditions: RichConditions<Fact>, in reachability: Reachability) -> Bool {
        reachability.admits(conditions)
    }
}
