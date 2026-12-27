/// A world state usable by the GOAP planner.
///
/// Conforming types describe the facts that make up an agent's view of the
/// world. The planner searches over states by checking action preconditions,
/// applying effects, and measuring distance to a goal.
///
/// `Conditions` describes a partial test against a state (a goal or an action's
/// precondition). `Effects` describes a change to apply (an action's effect).
/// They are associated types so each conforming state type can choose the
/// representation that fits best — bitmasks for performance, dictionaries for
/// flexibility.
public protocol WorldState: Hashable, Sendable {
    /// A partial description of facts to test against a state.
    associatedtype Conditions: Sendable
    /// A description of how an action changes a state.
    associatedtype Effects: Sendable
    /// What `reachability(with:)` works out: for each fact, everything it
    /// could come to hold. `Never` for a state type that works out nothing,
    /// which is the default.
    associatedtype Reachability: Sendable = Never

    /// Whether this state satisfies every fact described by `conditions`.
    func satisfies(_ conditions: Conditions) -> Bool

    /// A new state with `effects` applied. Facts not mentioned by `effects`
    /// are unchanged.
    func applying(_ effects: Effects) -> Self

    /// An admissible heuristic estimate of the cost from this state to any
    /// state that satisfies `conditions`. Must never overestimate, or A* will
    /// no longer be guaranteed optimal.
    func heuristicDistance(to conditions: Conditions) -> Int

    /// A hash of the whole state, for the table a search keeps of the states
    /// it has reached. Equal states must give equal values; different states
    /// should give different ones as often as 64 bits allow.
    ///
    /// There is nothing to do to conform: the default is `hashValue`. Give
    /// your own when the state can mix its words more cheaply than `Hasher`
    /// does. A search hashes every state it generates, and for states as
    /// small as the two this package provides that one call to `Hasher` cost
    /// more than checking the preconditions, applying the effects and
    /// measuring the distance put together; both give their own.
    ///
    /// The value need not be well spread — the planner multiplies it out
    /// before use — but two states that differ should differ in it, whichever
    /// facts they differ in. It may be the same from one run of the program
    /// to the next, which `hashValue` is not. That makes collisions something
    /// an adversary who chooses the states could arrange; if yours come from
    /// one, keep the default.
    var searchHash: UInt64 { get }

    /// Everything the facts of this state could come to hold through
    /// `actions`, taken generously: each fact by itself, an effect adding to
    /// what its fact can be and nothing ever taking a possibility away. Every
    /// state the actions really reach lies within it; many states within it
    /// are never reached. `nil` when the state type works nothing out.
    ///
    /// `GOAPPlanner.plan` asks this once before a search over a fixed list
    /// of actions, and does not search for a goal that cannot hold even
    /// within it: no order of the actions could bring it about. The answer
    /// has to err on one side only. Leaving a possibility out makes `plan`
    /// return `nil` for a goal that has a plan; letting too much in only
    /// costs the searches it would have saved.
    ///
    /// There is nothing to do to conform: the default works nothing out, and
    /// every search runs as it always did. The two states this package
    /// provides give their own.
    func reachability<Action: GOAPAction>(with actions: [Action]) -> Reachability? where Action.State == Self

    /// Whether `conditions` could all hold of some state within
    /// `reachability`. `false` is a promise that they hold of none, and so
    /// of no state the actions reach; `true` promises nothing.
    static func mayHold(_ conditions: Conditions, in reachability: Reachability) -> Bool

    /// A state equal to this one that shares no storage with it, nor with
    /// any other copy of it.
    ///
    /// A state type may keep part of what it holds in storage its copies
    /// share until one of them writes to it. Every copy then counts a
    /// reference to that storage, and a search copies states all the time:
    /// searches on several threads that start from copies of one state
    /// write to one count, and slow each other down. A search that starts
    /// from an unshared state shares none of the state's storage with the
    /// others. What the actions hold and write into the states they make
    /// is theirs, and stays shared.
    ///
    /// `GOAPPlanScheduler.submitSearch` and `submitUpdate` ask for this on
    /// the worker, before the search. Work of your own that plans on
    /// several threads from copies of one state should ask for it too,
    /// once, on the thread that will search.
    ///
    /// The default returns the state as it is, which is right for a state
    /// that refers to nothing. A state type of your own that holds an
    /// array, a dictionary, a set, a long string or an object should give
    /// its own, if searches from its copies are to run on several threads:
    /// a copy of each, made so that nothing is shared. `RichWorldState`
    /// gives its own.
    func unshared() -> Self
}

extension WorldState where Reachability == Never {
    /// The default: nothing is worked out, and `GOAPPlanner.plan` searches
    /// for every goal.
    @inlinable
    public func reachability<Action: GOAPAction>(with actions: [Action]) -> Never? where Action.State == Self {
        nil
    }

    /// The default, for a state type that works out no reachability. There
    /// is never one to ask about, so this is never called.
    @inlinable
    public static func mayHold(_ conditions: Conditions, in reachability: Never) -> Bool {}
}

extension WorldState {
    /// The default: `hashValue`, which is right for any state and costs a
    /// call to `Hasher`.
    @inlinable
    public var searchHash: UInt64 { UInt64(truncatingIfNeeded: hashValue) }

    /// The default: the state as it is, which is right for a state that
    /// refers to nothing.
    @inlinable
    public func unshared() -> Self { self }
}

/// A world state that can turn an action's effects into goal conditions.
///
/// Hierarchical planning uses this to derive a composite action's default
/// sub-goal from its declared `effects`. It is a separate protocol so that a
/// plain `WorldState` needs nothing beyond the three planning requirements;
/// a state type that doesn't adopt it can still be used in a hierarchy by
/// giving every composite an explicit sub-goal.
public protocol PinnableWorldState: WorldState {
    /// Conditions that are met once `effects` have been delivered, read off
    /// this state — the state the effects produce. Facts that `effects`
    /// doesn't mention are unconstrained.
    ///
    /// Call this on the state *after* applying `effects`. An absolute effect
    /// pins its fact to the value it has here. A relative effect becomes a
    /// bound in the direction of the change: "add 3 to ammo" applied at 5
    /// turns into "ammo is at least 8", so a route that delivers more than
    /// was declared still counts.
    func conditions(pinning effects: Effects) -> Conditions
}
