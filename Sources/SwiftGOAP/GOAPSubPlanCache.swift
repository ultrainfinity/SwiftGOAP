#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A cache of expanded sub-plans, shared by any number of hierarchical
/// searches — one agent re-planning every tick, or many agents of one type.
///
/// When `GOAPPlanner.planHierarchically` reaches a sub-planner it normally
/// searches a fresh sub-plan from the state the agent is in. With a cache it
/// first looks for a sub-plan that was already found for that sub-planner
/// from an *equivalent* state, and reuses it: the cached steps are replayed
/// on the actual state, so the trajectory is exact. Failures are cached too,
/// so a sub-planner that can't be expanded from some state isn't searched for
/// again.
///
/// Two states are equivalent when the cache's projection maps them to the
/// same value. By default the projection is the identity, which is always
/// correct. A narrower projection — for example keeping only the facts a
/// sub-hierarchy reads or writes, see `init(capacity:relevantMasks:)` for
/// `BooleanWorldState` — lets agents that differ in unrelated facts share
/// entries, but it is only correct when it keeps every fact that the
/// sub-planner's children (their preconditions, effects and `cost(in:)`), its
/// `subGoal(from:)` and its `childrenFor` closure depend on, all the way down
/// the hierarchy.
///
/// Entries are keyed by sub-planner *name*: give every sub-planner a name that
/// is unique among those sharing a cache. Call `invalidate()` whenever a
/// sub-planner's children, costs or goal logic change.
///
/// The cache is bounded: when it holds `capacity` entries, the least recently
/// used quarter is evicted. It is safe to share between threads.
public final class GOAPSubPlanCache<Primitive: GOAPAction>: @unchecked Sendable {
    public typealias State = Primitive.State
    public typealias Projection = @Sendable (_ subPlanner: String, _ state: State) -> State
    typealias Expansion = Result<GOAPHierarchicalPlan<Primitive>, GOAPHierarchyError>

    /// Counters since the cache was created.
    public struct Statistics: Sendable, Equatable {
        /// Lookups answered from the cache (successful and failed sub-plans).
        public var hits = 0
        /// Of `hits`, those that returned a cached failure.
        public var negativeHits = 0
        /// Lookups that had to run a search.
        public var misses = 0
        /// Entries dropped to stay within `capacity`.
        public var evictions = 0
        /// Times `invalidate()` was called.
        public var invalidations = 0

        /// `hits / (hits + misses)`, or 0 before the first lookup.
        public var hitRate: Double {
            let total = hits + misses
            return total == 0 ? 0 : Double(hits) / Double(total)
        }
    }

    struct Key: Hashable {
        let subPlanner: String
        let state: State
        /// Levels still allowed below the sub-plan's own level.
        let budget: Int
        let maxNodes: Int
        let attempts: Int
    }

    private struct Entry {
        let result: Expansion
        /// The level the result was found at; failures name levels, so a
        /// result reused at another level is shifted.
        let depth: Int
        var lastUse: UInt64
    }

    /// Most entries kept at once. 0 disables storing.
    public let capacity: Int
    private let project: Projection?
    private let lock = GOAPCacheLock()
    private var entries: [Key: Entry] = [:]
    private var clock: UInt64 = 0
    private var stats = Statistics()

    /// - Parameters:
    ///   - capacity: Most entries kept at once.
    ///   - projection: Maps a state to the part of it a sub-planner's
    ///     expansion depends on. `nil` keeps the whole state.
    public init(capacity: Int = 4096, projection: Projection? = nil) {
        self.capacity = max(0, capacity)
        self.project = projection
    }

    /// Number of entries held.
    public var count: Int { lock.withLock { entries.count } }

    /// Counters since the cache was created.
    public var statistics: Statistics { lock.withLock { stats } }

    /// Drops every entry. Call it when the actions, costs or goals of any
    /// sub-planner using the cache change.
    public func invalidate() {
        lock.withLock {
            entries.removeAll(keepingCapacity: true)
            stats.invalidations += 1
        }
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
    func lookup(_ key: Key, depth: Int, from start: State) -> Expansion? {
        let found: Entry? = lock.withLock {
            guard var entry = entries[key] else {
                stats.misses += 1
                return nil
            }
            clock &+= 1
            entry.lastUse = clock
            entries[key] = entry
            stats.hits += 1
            if case .failure = entry.result { stats.negativeHits += 1 }
            return entry
        }
        guard let found else { return nil }
        switch found.result {
        case .success(let plan):
            return .success(Self.replay(plan, from: start))
        case .failure(let error):
            return .failure(Self.shift(error, by: depth - found.depth))
        }
    }

    func store(_ key: Key, _ result: Expansion, depth: Int) {
        guard capacity > 0 else { return }
        lock.withLock {
            if entries.count >= capacity, entries[key] == nil { evictLocked() }
            clock &+= 1
            entries[key] = Entry(result: result, depth: depth, lastUse: clock)
        }
    }

    private func evictLocked() {
        let drop = max(1, entries.count / 4)
        let victims = entries.sorted { $0.value.lastUse < $1.value.lastUse }.prefix(drop)
        for victim in victims { entries.removeValue(forKey: victim.key) }
        stats.evictions += drop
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

    static func shift(_ error: GOAPHierarchyError, by delta: Int) -> GOAPHierarchyError {
        guard delta != 0 else { return error }
        switch error {
        case .refinementFailed(let name, let depth):
            return .refinementFailed(subPlanner: name, depth: depth + delta)
        case .inconsistent(let name, let depth):
            return .inconsistent(after: name, depth: depth + delta)
        case .nodeLimitReached(let name, let depth):
            return .nodeLimitReached(subPlanner: name, depth: depth + delta)
        case .noPlan, .depthExceeded:
            return error
        }
    }
}

extension GOAPSubPlanCache where Primitive.State == BooleanWorldState {
    /// A cache whose entries for a sub-planner named in `relevantMasks` are
    /// keyed by the facts in its mask only; other sub-planners are keyed by
    /// the whole state. See `relevantMask(of:sampleStates:extra:)`.
    public convenience init(capacity: Int = 4096, relevantMasks: [String: UInt64]) {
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

/// A plain mutex, for deployment targets where `Synchronization.Mutex` isn't
/// available.
final class GOAPCacheLock: @unchecked Sendable {
    private let mutex: UnsafeMutablePointer<pthread_mutex_t>

    init() {
        mutex = .allocate(capacity: 1)
        mutex.initialize(to: pthread_mutex_t())
        pthread_mutex_init(mutex, nil)
    }

    deinit {
        pthread_mutex_destroy(mutex)
        mutex.deinitialize(count: 1)
        mutex.deallocate()
    }

    func withLock<R>(_ body: () throws -> R) rethrows -> R {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        return try body()
    }
}
