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
/// `BooleanWorldState` — lets agents that differ in unrelated facts share
/// entries. It is only correct when it keeps every fact that the
/// sub-planner's children (their preconditions, effects and `cost(in:)`), its
/// `subGoal(from:)` and its `childrenFor` closure depend on, all the way down
/// the hierarchy. A projection that drops one of those gives plans that
/// differ from the uncached ones, without any error.
///
/// Entries are keyed by sub-planner *name*: give every sub-planner a name that
/// is unique among those sharing a cache. Call `invalidate()` whenever a
/// sub-planner's children, costs or goal logic change.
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

    typealias Expansion = Result<GOAPHierarchicalPlan<Primitive>, GOAPHierarchyError>

    /// Counters since the cache was created.
    public struct Statistics: Sendable, Equatable {
        /// Lookups answered from the cache (successful and failed sub-plans).
        public internal(set) var hits = 0
        /// Of `hits`, those that returned a cached failure.
        public internal(set) var negativeHits = 0
        /// Lookups that had to run a search.
        public internal(set) var misses = 0
        /// Entries dropped to stay within `capacity`.
        public internal(set) var evictions = 0
        /// Times `invalidate()` was called.
        public internal(set) var invalidations = 0

        /// `hits / (hits + misses)`, or 0 before the first lookup.
        public var hitRate: Double {
            let total = hits + misses
            return total == 0 ? 0 : Double(hits) / Double(total)
        }
    }

    struct Key: Hashable, Sendable {
        let subPlanner: String
        let state: State
        /// Levels still allowed below the sub-plan's own level.
        let budget: Int
        let maxNodes: Int
        let attempts: Int
    }

    private struct Entry: Sendable {
        let result: Expansion
        /// The level the result was found at; failures name levels, so a
        /// result reused at another level is shifted.
        let depth: Int
        var lastUse: UInt64
    }

    /// Most entries kept at once. 0 keeps nothing: every lookup is a miss.
    public let capacity: Int

    /// Counters since the cache was created.
    public private(set) var statistics = Statistics()

    /// Whether lookups are made at all. Off only for the placeholder the
    /// planner passes around when the caller gave no cache.
    let isOn: Bool
    private let project: Projection?
    private var entries: [Key: Entry] = [:]
    private var clock: UInt64 = 0

    /// - Parameters:
    ///   - capacity: Most entries kept at once.
    ///   - projection: Maps a state to the part of it a sub-planner's
    ///     expansion depends on. `nil` keeps the whole state.
    public init(capacity: Int = 4096, projection: Projection? = nil) {
        self.capacity = Swift.max(0, capacity)
        self.project = projection
        self.isOn = true
    }

    private init(off: Void) {
        self.capacity = 0
        self.project = nil
        self.isOn = false
    }

    /// The cache the planner threads through a search that was given none.
    /// Nothing is looked up in it and nothing is stored.
    static var off: GOAPSubPlanCache { GOAPSubPlanCache(off: ()) }

    /// Number of entries held.
    public var count: Int { entries.count }

    /// Drops every entry. Call it when the actions, costs or goals of any
    /// sub-planner using the cache change.
    public mutating func invalidate() {
        entries.removeAll(keepingCapacity: true)
        statistics.invalidations += 1
    }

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

    /// The cached expansion for `key`, replayed from `start` at `depth`.
    mutating func lookup(_ key: Key, depth: Int, from start: State) -> Expansion? {
        guard let index = entries.index(forKey: key) else {
            statistics.misses += 1
            return nil
        }
        clock &+= 1
        entries.values[index].lastUse = clock
        let found = entries.values[index]
        statistics.hits += 1
        switch found.result {
        case .success(let plan):
            return .success(Self.replay(plan, from: start))
        case .failure(let error):
            statistics.negativeHits += 1
            return .failure(Self.shift(error, by: depth - found.depth))
        }
    }

    mutating func store(_ key: Key, _ result: Expansion, depth: Int) {
        guard capacity > 0 else { return }
        if entries.count >= capacity, entries[key] == nil { evict() }
        clock &+= 1
        entries[key] = Entry(result: result, depth: depth, lastUse: clock)
    }

    private mutating func evict() {
        let drop = Swift.max(1, entries.count / 4)
        // Every entry has its own `lastUse`, so the order is total and the
        // choice of victims does not depend on how the dictionary iterates.
        let victims = entries.sorted { $0.value.lastUse < $1.value.lastUse }.prefix(drop)
        for victim in victims { entries.removeValue(forKey: victim.key) }
        statistics.evictions += drop
    }

    /// `plan` walked again from `start`: same steps, trajectory recomputed.
    static func replay(
        _ plan: GOAPHierarchicalPlan<Primitive>,
        from start: State
    ) -> GOAPHierarchicalPlan<Primitive> {
        if plan.states[0] == start { return plan }
        var steps: [GOAPHierarchicalPlan<Primitive>.Step] = []
        steps.reserveCapacity(plan.steps.count)
        var states: [State] = [start]
        states.reserveCapacity(plan.states.count)
        var actual = start
        for step in plan.steps {
            switch step {
            case .primitive(let action):
                actual = actual.applying(action.effects)
                steps.append(step)
            case .subPlan(let subPlanner, let inner):
                let replayed = replay(inner, from: actual)
                actual = replayed.states[replayed.states.count - 1]
                steps.append(.subPlan(subPlanner, replayed))
            }
            states.append(actual)
        }
        return GOAPHierarchicalPlan(steps: steps, states: states)
    }

    /// `error` as it reads `delta` levels further down: every case that names
    /// a level names it counted from the top.
    static func shift(_ error: GOAPHierarchyError, by delta: Int) -> GOAPHierarchyError {
        guard delta != 0 else { return error }
        switch error {
        case .refinementFailed(let name, let depth):
            return .refinementFailed(subPlanner: name, depth: depth + delta)
        case .inconsistent(let name, let depth):
            return .inconsistent(after: name, depth: depth + delta)
        case .nodeLimitReached(let name, let depth):
            return .nodeLimitReached(subPlanner: name, depth: depth + delta)
        case .depthExceeded(let name, let depth):
            return .depthExceeded(subPlanner: name, depth: depth + delta)
        case .noPlan:
            return error
        }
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
    /// and effects of its children and the mask of its sub-goal, recursively
    /// through nested sub-planners. Children and sub-goals are asked for in
    /// every state of `sampleStates` (they may depend on the state); add the
    /// bits any `cost(in:)` or `childrenFor` closure reads in `extra`.
    public static func relevantMask(
        of subPlanner: GOAPSubPlanner<Primitive>,
        sampleStates: [BooleanWorldState],
        extra: UInt64 = 0
    ) -> UInt64 {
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
