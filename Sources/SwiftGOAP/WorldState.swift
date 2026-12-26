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
}

extension WorldState {
    @inlinable
    public var searchHash: UInt64 { UInt64(truncatingIfNeeded: hashValue) }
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
