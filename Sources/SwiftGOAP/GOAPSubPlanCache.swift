/// A cache of expanded sub-plans, for hierarchical searches that keep meeting
/// the same sub-problems — one agent re-planning every tick, or many agents
/// of one type planned for one after another.
///
/// When `GOAPPlanner.planHierarchically` reaches a sub-planner it normally
/// searches a fresh sub-plan from the state the agent is in. Given a cache it
/// first looks for a sub-plan that was already found for that sub-planner
/// from an *equivalent* state, and reuses it: the cached steps are replayed
/// on the actual state, so the trajectory is exact. Failures are cached too,
/// so a sub-planner that can't be expanded from some state isn't searched for
/// again.
///
/// ```swift
/// var cache = GOAPSubPlanCache<BasicAction<BooleanWorldState>>(relevantMasks: masks)
/// for npc in npcs {
///     let result = planner.planHierarchically(
///         from: npc.state, goal: goal, tasks: tasks, cache: &cache
///     )
/// }
/// ```
///
/// Two states are equivalent when the cache's projection maps them to the
/// same value. By default the projection is the identity, which is always
/// correct but rarely hits: any fact that differs, relevant or not, makes a
/// new entry. A narrower projection — keeping only the facts a sub-hierarchy
/// reads or writes, see `init(capacity:relevantMasks:)` for
/// `BooleanWorldState` and `init(capacity:relevantFacts:)` for
/// `RichWorldState` — lets agents that differ in unrelated facts share
/// entries. It is only correct when it keeps every fact that the
/// sub-planner's children (their preconditions, effects and `cost(in:)`), its
/// `subGoal(from:)` and its `childrenFor` closure depend on, all the way down
/// the hierarchy.
///
/// A projection that drops one of those is caught only in part. Before a
/// cached sub-plan is handed out for a state other than the one it was found
/// in, its steps are walked on that state: if a precondition fails on the way
/// or the sub-goal is not reached, the entry is set aside and the sub-planner
/// is searched for afresh (`Statistics.rejections` counts these, and should
/// stay at 0). A cached sub-plan that still works but is not the one a search
/// would choose — a dearer route, where the cost depends on a dropped fact —
/// goes unnoticed, and so does a cached failure.
///
/// Entries are keyed by sub-planner *name*, so a name has to stand for one
/// expansion: the same children, sub-goal and costs all the way down. Give
/// every sub-planner a name that is unique among those sharing a cache — a
/// sub-planner built per state by a `childrenFor` closure included — and call
/// `invalidate()` whenever a sub-planner's children, costs or goal logic
/// change.
///
/// The cache is a value, like everything else in the package: it is passed
/// `inout`, takes no lock and needs nothing from the platform. Keep one
/// wherever the planning happens — per thread, per actor, per group of agents
/// planned together. Caches do not talk to each other; a copy starts with the
/// entries the original had and goes its own way.
///
/// It is bounded: when it holds `capacity` entries, the least recently used
/// quarter is evicted.
public struct GOAPSubPlanCache<Primitive: GOAPAction>: Sendable {
    public typealias State = Primitive.State

    /// Maps a state to the part of it a sub-planner's expansion depends on.
    public typealias Projection = @Sendable (_ subPlanner: String, _ state: State) -> State

    @usableFromInline typealias Expansion = Result<GOAPHierarchicalPlan<Primitive>, GOAPHierarchyError>

    /// Counters since the cache was created.
    public struct Statistics: Sendable, Equatable {
        /// Lookups answered from the cache (successful and failed sub-plans).
        @inlinable public var hits: Int { _hits }
        /// Of `hits`, those that returned a cached failure.
        @inlinable public var negativeHits: Int { _negativeHits }
        /// Lookups that had to run a search.
        @inlinable public var misses: Int { _misses }
        /// Of `misses`, those where an entry was found but its steps did not
        /// fit the actual state. Anything above 0 means the projection drops
        /// a fact some sub-planner depends on.
        @inlinable public var rejections: Int { _rejections }
        /// Entries dropped to stay within `capacity`.
        @inlinable public var evictions: Int { _evictions }
        /// Times `invalidate()` was called.
        @inlinable public var invalidations: Int { _invalidations }

        // The counters themselves. Internal, and visible to inlined code so
        // that a lookup made from a client's build can count without a call.
        @usableFromInline var _hits = 0
        @usableFromInline var _negativeHits = 0
        @usableFromInline var _misses = 0
        @usableFromInline var _rejections = 0
        @usableFromInline var _evictions = 0
        @usableFromInline var _invalidations = 0

        @usableFromInline init() {}

        /// `hits / (hits + misses)`, or 0 before the first lookup.
        public var hitRate: Double {
            let total = hits + misses
            return total == 0 ? 0 : Double(hits) / Double(total)
        }
    }

    @usableFromInline
    struct Key: Hashable, Sendable {
        @usableFromInline let subPlanner: String
        @usableFromInline let state: State
        /// Levels still allowed below the sub-plan's own level.
        @usableFromInline let budget: Int
        @usableFromInline let maxNodes: Int
        @usableFromInline let attempts: Int

        @inlinable
        init(subPlanner: String, state: State, budget: Int, maxNodes: Int, attempts: Int) {
            self.subPlanner = subPlanner
            self.state = state
            self.budget = budget
            self.maxNodes = maxNodes
            self.attempts = attempts
        }

        // Written out so that they can be inlined and specialised for the
        // state: every lookup hashes a key and compares it. They are what
        // the compiler's own would be — every field, in the order stored.
        @inlinable
        static func == (lhs: Key, rhs: Key) -> Bool {
            lhs.subPlanner == rhs.subPlanner && lhs.state == rhs.state && lhs.budget == rhs.budget
                && lhs.maxNodes == rhs.maxNodes && lhs.attempts == rhs.attempts
        }

        @inlinable
        func hash(into hasher: inout Hasher) {
            hasher.combine(subPlanner)
            hasher.combine(state)
            hasher.combine(budget)
            hasher.combine(maxNodes)
            hasher.combine(attempts)
        }
    }

    @usableFromInline
    struct Entry: Sendable {
        @usableFromInline let result: Expansion
        /// The level the result was found at; failures name levels, so a
        /// result reused at another level is shifted.
        @usableFromInline let depth: Int
        @usableFromInline var lastUse: UInt64

        @inlinable
        init(result: Expansion, depth: Int, lastUse: UInt64) {
            self.result = result
            self.depth = depth
            self.lastUse = lastUse
        }
    }

    /// Most entries kept at once. 0 keeps nothing: every lookup is a miss.
    public let capacity: Int

    /// Counters since the cache was created.
    @inlinable public var statistics: Statistics { _statistics }

    /// Whether lookups are made at all. Off only for the placeholder the
    /// planner passes around when the caller gave no cache.
    @usableFromInline let isOn: Bool
    @usableFromInline let project: Projection?
    @usableFromInline var entries: [Key: Entry]
    @usableFromInline var clock: UInt64
    @usableFromInline var _statistics: Statistics

    /// - Parameters:
    ///   - capacity: Most entries kept at once.
    ///   - projection: Maps a state to the part of it a sub-planner's
    ///     expansion depends on. `nil` keeps the whole state.
    public init(capacity: Int = 4096, projection: Projection? = nil) {
        self.capacity = Swift.max(0, capacity)
        self.project = projection
        self.isOn = true
        self.entries = [:]
        self.clock = 0
        self._statistics = Statistics()
    }

    @inlinable
    init(off: Void) {
        self.capacity = 0
        self.project = nil
        self.isOn = false
        self.entries = [:]
        self.clock = 0
        self._statistics = Statistics()
    }

    /// The cache the planner threads through a search that was given none.
    /// Nothing is looked up in it and nothing is stored.
    @inlinable static var off: GOAPSubPlanCache { GOAPSubPlanCache(off: ()) }

    /// Number of entries held.
    @inlinable public var count: Int { entries.count }

    /// Drops every entry. Call it when the actions, costs or goals of any
    /// sub-planner using the cache change.
    public mutating func invalidate() {
        entries.removeAll(keepingCapacity: true)
        _statistics._invalidations += 1
    }

    @inlinable
    func key(
        for subPlanner: String,
        state: State,
        depth: Int,
        maxDepth: Int,
        maxNodes: Int,
        attempts: Int
    ) -> Key {
        Key(
            subPlanner: subPlanner,
            state: project?(subPlanner, state) ?? state,
            budget: maxDepth - depth,
            maxNodes: maxNodes,
            attempts: attempts
        )
    }

    /// The cached expansion for `key`, replayed from `start` at `depth`
    /// towards `goal`, the sub-goal the sub-planner has there. `nil` when
    /// there is no entry, or when the cached steps do not fit `start`.
    @inlinable
    mutating func lookup(
        _ key: Key,
        depth: Int,
        from start: State,
        reaching goal: State.Conditions
    ) -> Expansion? {
        guard let index = entries.index(forKey: key) else {
            _statistics._misses += 1
            return nil
        }
        let found = entries.values[index]
        let answer: Expansion
        switch found.result {
        case .success(let plan):
            guard let replayed = Self.replay(plan, from: start, reaching: goal) else {
                // The projection let through a state the plan was not made
                // for. Search instead; the result takes the entry's place.
                _statistics._misses += 1
                _statistics._rejections += 1
                return nil
            }
            answer = .success(replayed)
        case .failure(let error):
            _statistics._negativeHits += 1
            answer = .failure(Self.shift(error, by: depth - found.depth))
        }
        clock &+= 1
        entries.values[index].lastUse = clock
        _statistics._hits += 1
        return answer
    }

    @inlinable
    mutating func store(_ key: Key, _ result: Expansion, depth: Int) {
        guard capacity > 0 else { return }
        if entries.count >= capacity, entries[key] == nil { evict() }
        clock &+= 1
        entries[key] = Entry(result: result, depth: depth, lastUse: clock)
    }

    @inlinable
    mutating func evict() {
        let drop = Swift.max(1, entries.count / 4)
        // Every entry has its own `lastUse`, so the order is total and the
        // choice of victims does not depend on how the dictionary iterates.
        let victims = entries.sorted { $0.value.lastUse < $1.value.lastUse }.prefix(drop)
        for victim in victims { entries.removeValue(forKey: victim.key) }
        _statistics._evictions += drop
    }

    /// `plan` walked again from `start`: same steps, trajectory recomputed.
    /// `nil` when the steps do not fit — a precondition does not hold where
    /// its step comes up, or the walk does not end in a state satisfying
    /// `goal` — which cannot happen while the projection keeps every fact the
    /// sub-planner depends on.
    @inlinable
    static func replay(
        _ plan: GOAPHierarchicalPlan<Primitive>,
        from start: State,
        reaching goal: State.Conditions
    ) -> GOAPHierarchicalPlan<Primitive>? {
        // Found in this very state: nothing to recompute, nothing to doubt.
        if plan.states[0] == start { return plan }
        var steps: [GOAPHierarchicalPlan<Primitive>.Step] = []
        steps.reserveCapacity(plan.steps.count)
        var states: [State] = [start]
        states.reserveCapacity(plan.states.count)
        var actual = start
        for step in plan.steps {
            switch step {
            case .primitive(let action):
                guard actual.satisfies(action.preconditions) else { return nil }
                actual = actual.applying(action.effects)
                steps.append(step)
            case .subPlan(let subPlanner, let inner):
                guard actual.satisfies(subPlanner.preconditions),
                      let replayed = replay(inner, from: actual, reaching: subPlanner.subGoal(from: actual))
                else { return nil }
                actual = replayed.states[replayed.states.count - 1]
                steps.append(.subPlan(subPlanner, replayed))
            }
            states.append(actual)
        }
        guard actual.satisfies(goal) else { return nil }
        return GOAPHierarchicalPlan(steps: steps, states: states)
    }

    /// `error` as it reads `delta` levels further down: every case that names
    /// a level names it counted from the top.
    @inlinable
    static func shift(_ error: GOAPHierarchyError, by delta: Int) -> GOAPHierarchyError {
        guard delta != 0 else { return error }
        switch error {
        case .refinementFailed(let name, let depth):
            return .refinementFailed(subPlanner: name, depth: depth + delta)
        case .inconsistent(let name, let depth):
            return .inconsistent(after: name, depth: depth + delta)
        case .nodeLimitReached(let name, let depth):
            return .nodeLimitReached(subPlanner: name, depth: depth + delta)
        // Neither of these is ever stored: a call that was stopped keeps
        // nothing it worked out afterwards.
        case .timeLimitReached(let name, let depth):
            return .timeLimitReached(subPlanner: name, depth: depth + delta)
        case .cancelled(let name, let depth):
            return .cancelled(subPlanner: name, depth: depth + delta)
        case .depthExceeded(let name, let depth):
            return .depthExceeded(subPlanner: name, depth: depth + delta)
        case .noPlan:
            return error
        }
    }
}

// `print` and `dump` show the counters under the names they are read by.
extension GOAPSubPlanCache.Statistics: CustomReflectable {
    public var customMirror: Mirror {
        Mirror(self, children: [
            "hits": hits, "negativeHits": negativeHits, "misses": misses,
            "rejections": rejections, "evictions": evictions, "invalidations": invalidations,
        ], displayStyle: .struct)
    }
}

extension GOAPSubPlanCache where Primitive.State == BooleanWorldState {
    /// A cache whose entries for a sub-planner named in `relevantMasks` are
    /// keyed by the facts in its mask only; other sub-planners are keyed by
    /// the whole state. See `relevantMask(of:sampleStates:extra:)`.
    public init(capacity: Int = 4096, relevantMasks: [String: UInt64]) {
        self.init(capacity: capacity, projection: { name, state in
            guard let mask = relevantMasks[name] else { return state }
            return BooleanWorldState(bits: state.bits & mask, mask: state.mask & mask)
        })
    }

    /// The facts that expanding `subPlanner` can read or write: preconditions
    /// and effects of its children and the facts its sub-goal names,
    /// recursively through nested sub-planners.
    ///
    /// Children and sub-goals are asked for in every state of `sampleStates`,
    /// since they may depend on the state: the samples have to cover every
    /// state in which a `childrenFor` closure gives other children or a
    /// `subGoal:` closure another goal. For sub-planners with fixed children
    /// and the default sub-goal one state is enough. With no samples there is
    /// nothing to go by, and the result keeps every fact.
    ///
    /// What cannot be seen this way are the facts a closure *reads* to decide:
    /// add the bits any `cost(in:)`, `childrenFor` or `subGoal:` closure looks
    /// at in `extra`.
    public static func relevantMask(
        of subPlanner: GOAPSubPlanner<Primitive>,
        sampleStates: [BooleanWorldState],
        extra: UInt64 = 0
    ) -> UInt64 {
        guard !sampleStates.isEmpty else { return .max }
        var mask = extra
        var visited: Set<String> = []
        func walk(_ planner: GOAPSubPlanner<Primitive>) {
            guard visited.insert(planner.name).inserted else { return }
            for state in sampleStates {
                mask |= planner.subGoal(from: state).mask
                for child in planner.subActions(in: state) {
                    mask |= child.preconditions.mask | child.effects.mask
                    if case .subPlanner(let nested) = child { walk(nested) }
                }
            }
        }
        walk(subPlanner)
        return mask
    }
}

extension GOAPSubPlanCache {
    /// A cache whose entries for a sub-planner named in `relevantFacts` are
    /// keyed by those facts only, with what they hold; other sub-planners
    /// are keyed by the whole state. See
    /// `relevantFacts(of:sampleStates:extra:)`.
    ///
    /// A numeric fact in the set is part of the key with its value, so
    /// agents holding 3 coins and 10 have entries of their own. That is
    /// what is needed wherever the amount is tested: by a child's
    /// precondition, a `cost(in:)`, a closure, a sub-goal written by hand.
    ///
    /// One case can do without it. Where the sub-hierarchy only adds to a
    /// number or subtracts from it, and the one condition on it is the
    /// default sub-goal of a sub-planner that does so — "a coin more than
    /// there was" — the amount does not change what to do: take the fact
    /// out of the set and those agents share an entry. The cached steps are
    /// replayed on the number the agent really has. This leans on the
    /// arithmetic being exact: next to `Int.max`, or for a real too large to
    /// differ from itself plus one, "a coin more" can hold without a step,
    /// and such an agent would be handed the steps all the same.
    @inlinable
    public init<Fact>(
        capacity: Int = 4096, relevantFacts: [String: Set<Fact>]
    ) where Primitive.State == RichWorldState<Fact> {
        let selections = relevantFacts.mapValues { RichSelection($0) }
        self.init(capacity: capacity, projection: { name, state in
            guard let selection = selections[name] else { return state }
            return state.keeping(selection)
        })
    }

    /// The facts that expanding `subPlanner` can read or write: those its
    /// children's preconditions and effects name and those its sub-goal
    /// names, recursively through nested sub-planners.
    ///
    /// Children and sub-goals are asked for in every state of `sampleStates`,
    /// since they may depend on the state: the samples have to cover every
    /// state in which a `childrenFor` closure gives other children or a
    /// `subGoal:` closure another goal. For sub-planners with fixed children
    /// and the default sub-goal one state is enough — one in which every
    /// number the sub-planners add to or subtract from is known, since the
    /// default sub-goal applies their effects to it. With no samples there
    /// is nothing to go by, and the result is every fact.
    ///
    /// What cannot be seen this way are the facts a closure *reads* to
    /// decide: add those any `cost(in:)`, `childrenFor` or `subGoal:` closure
    /// looks at in `extra`.
    public static func relevantFacts<Fact>(
        of subPlanner: GOAPSubPlanner<Primitive>,
        sampleStates: [RichWorldState<Fact>],
        extra: Set<Fact> = []
    ) -> Set<Fact> where Primitive.State == RichWorldState<Fact> {
        guard !sampleStates.isEmpty else { return Set(Fact.allCases) }
        var facts = extra
        var visited: Set<String> = []
        func walk(_ planner: GOAPSubPlanner<Primitive>) {
            guard visited.insert(planner.name).inserted else { return }
            for state in sampleStates {
                facts.formUnion(planner.subGoal(from: state).conditions.keys)
                for child in planner.subActions(in: state) {
                    facts.formUnion(child.preconditions.conditions.keys)
                    facts.formUnion(child.effects.effects.keys)
                    if case .subPlanner(let nested) = child { walk(nested) }
                }
            }
        }
        walk(subPlanner)
        return facts
    }
}
