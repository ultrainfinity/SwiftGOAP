/// An action the planner can sequence into a plan.
///
/// An action is enabled when its `preconditions` are satisfied, and changes
/// the world according to its `effects`. `cost` is the weight A* uses to
/// minimize total plan cost. Costs must be non-negative; using cost ≥ 1 keeps
/// the standard "unsatisfied facts" heuristic admissible in the simplest case.
///
/// For dynamic cost — vary by distance, urgency, world conditions — override
/// `cost(in:)`. The default implementation returns the static `cost`. An
/// action with a dynamic cost should also declare `minimumCost`, the least
/// that cost can be.
public protocol GOAPAction: Sendable {
    associatedtype State: WorldState

    var name: String { get }
    var cost: Int { get }
    var preconditions: State.Conditions { get }
    var effects: State.Effects { get }

    /// The cost of this action when evaluated in `state`. Defaults to `cost`.
    /// Override to make cost depend on the state (e.g. "travel to X" should
    /// cost more when X is far).
    func cost(in state: State) -> Int

    /// A lower bound on `cost(in:)`: the action never costs less than this,
    /// whatever the state. Defaults to 0, which promises nothing.
    ///
    /// Declare it when you override `cost(in:)`. The planner checks every step
    /// it takes against the bound. In a debug build it stops with a
    /// precondition failure when `cost(in:)` returns less — a cost that dips
    /// below what was promised is almost always a bug in the cost function.
    /// In a release build the search carries on with the cost the step
    /// reported: the plan is still the cheapest for the costs as they are,
    /// and a shipped game does not go down over a cost function.
    ///
    /// The planner also uses the bound to skip goals that cannot win under
    /// `.maxUtility`. That is where a broken bound shows in a release build:
    /// a goal skipped on the strength of it might have been the better one.
    ///
    /// A bound of 1 or more on every action is what keeps the "unsatisfied
    /// facts" heuristic from overestimating in the simplest case.
    var minimumCost: Int { get }
}

extension GOAPAction {
    @inlinable public func cost(in state: State) -> Int { cost }
    @inlinable public var minimumCost: Int { 0 }
}

/// A concrete `GOAPAction` value type. Use this when you don't need to attach
/// per-action behaviour beyond the planning data — domain code can wire up
/// execution by switching on `name`.
public struct BasicAction<State: WorldState>: GOAPAction, Sendable {
    public let name: String
    public let cost: Int
    public let preconditions: State.Conditions
    public let effects: State.Effects

    /// A basic action costs the same in every state, so the bound is exact.
    @inlinable public var minimumCost: Int { cost }

    public init(
        name: String,
        cost: Int = 1,
        preconditions: State.Conditions,
        effects: State.Effects
    ) {
        self.name = name
        self.cost = cost
        self.preconditions = preconditions
        self.effects = effects
    }
}

/// An action that is also a planner over actions of its own.
///
/// At the level that contains it, a composite action is an ordinary action:
/// the planner sequences it by its `preconditions`, `effects` and `cost`.
/// When execution reaches it, it is expanded — a sub-plan is searched over
/// `subActions(in:)` from the state the agent is actually in, aiming at
/// `subGoal(from:)`. Sub-actions may themselves be composite, to any depth.
///
/// The declared `effects` are a promise, not a recipe: the sub-plan is free to
/// reach the goal by any route, and the state it ends in replaces the state
/// the declaration predicted.
public protocol GOAPCompositeAction: GOAPAction {
    associatedtype SubAction: GOAPAction where SubAction.State == State

    /// Actions the sub-plan may take in `state`. Asked for every state the
    /// sub-plan search visits — like the `actionsFor:` closure of
    /// `GOAPPlanner.plan` — so the set can depend on where the search is.
    /// Keep it cheap and deterministic.
    func subActions(in state: State) -> [SubAction]

    /// Goal of the sub-plan when the composite starts in `state`. When `State`
    /// is a `PinnableWorldState` this defaults to the composite's `effects`,
    /// pinned to the values they produce in `state`; for any other state type
    /// the conforming type has to supply it.
    func subGoal(from state: State) -> State.Conditions
}

extension GOAPCompositeAction where State: PinnableWorldState {
    public func subGoal(from state: State) -> State.Conditions {
        state.applying(effects).conditions(pinning: effects)
    }
}

/// The ready-made `GOAPCompositeAction`. Its children are `GOAPTask`s, so a
/// sub-planner can hold primitives and further sub-planners side by side.
///
/// It is also the form every composite takes inside a task set: wrap a
/// hand-written `GOAPCompositeAction` with `init(_:)` to put it in a
/// `GOAPTask` and have `planHierarchically` expand it.
///
/// Give the children as a list (`children:`) where they do not depend on
/// the state. `planHierarchically` then searches a sub-planner's level
/// over that list as it stands. Children from a closure (`childrenFor:`,
/// or a wrapped composite) are asked for in every state the search
/// expands, and a list is made of them there, each task copied into it.
public struct GOAPSubPlanner<Primitive: GOAPAction>: GOAPCompositeAction, Sendable {
    public typealias State = Primitive.State
    public typealias SubAction = GOAPTask<Primitive>

    public let name: String
    /// The cost when no `dynamicCost` was given.
    public let cost: Int
    public let preconditions: State.Conditions
    public let effects: State.Effects
    /// The least `cost(in:)` returns: `cost` itself when no `dynamicCost` was
    /// given, otherwise the bound passed to the initializer (0 by default).
    public let minimumCost: Int
    /// The closures a sub-planner is made of, and its children where they
    /// are a list, behind one reference. A sub-planner is copied into every
    /// plan it is a step of: with these as stored properties each copy
    /// counted a reference for every one of them, and with one reference
    /// it counts one.
    @usableFromInline let parts: Parts

    @usableFromInline
    final class Parts: Sendable {
        @usableFromInline let resolveCost: (@Sendable (Primitive.State) -> Int)?
        @usableFromInline let resolveChildren: @Sendable (Primitive.State) -> [GOAPTask<Primitive>]
        @usableFromInline let resolveSubGoal: @Sendable (Primitive.State) -> Primitive.State.Conditions
        /// The children when they are the same in every state, each with
        /// its place among them: the list a level of `planHierarchically`
        /// searches over. A search only reads a list it is given, where
        /// children that come from `resolveChildren` are an array handed
        /// out, and copied task by task, for every state the search
        /// expands. `nil` for children that depend on the state.
        @usableFromInline let fixedChildren: [GOAPIndexedTask<Primitive>]?

        @inlinable
        init(
            resolveCost: (@Sendable (Primitive.State) -> Int)?,
            resolveChildren: @escaping @Sendable (Primitive.State) -> [GOAPTask<Primitive>],
            resolveSubGoal: @escaping @Sendable (Primitive.State) -> Primitive.State.Conditions,
            fixedChildren: [GOAPIndexedTask<Primitive>]?
        ) {
            self.resolveCost = resolveCost
            self.resolveChildren = resolveChildren
            self.resolveSubGoal = resolveSubGoal
            self.fixedChildren = fixedChildren
        }
    }

    @inlinable var resolveCost: (@Sendable (State) -> Int)? { parts.resolveCost }
    @inlinable var resolveChildren: @Sendable (State) -> [GOAPTask<Primitive>] { parts.resolveChildren }
    @inlinable var resolveSubGoal: @Sendable (State) -> State.Conditions { parts.resolveSubGoal }
    @inlinable var fixedChildren: [GOAPIndexedTask<Primitive>]? { parts.fixedChildren }

    /// Creates a sub-planner whose children are generated per state.
    ///
    /// - Parameters:
    ///   - name: Identifies the sub-planner in plans and in errors.
    ///   - cost: The cost the containing level plans with.
    ///   - dynamicCost: Overrides `cost` with a value computed from the state
    ///     the sub-planner would start in. The containing level picks its
    ///     route by this number, so the closer it is to what the sub-plan
    ///     really costs, the better the route.
    ///   - minimumCost: The least `dynamicCost` returns in any state. Leave
    ///     it out to get `cost` when there is no `dynamicCost`, and 0 — no
    ///     promise — when there is one. A bound that cannot be true is a
    ///     precondition failure here, where it is declared: a negative one,
    ///     or one above `cost` when there is no `dynamicCost`.
    ///   - preconditions: What must hold for the containing level to use the
    ///     sub-planner.
    ///   - effects: What the sub-planner promises to the containing level.
    ///   - childrenFor: The tasks the sub-plan may take in a given state;
    ///     asked for every state the sub-plan search visits.
    ///   - subGoal: The sub-plan's goal, computed from the state the
    ///     sub-planner starts in.
    @inlinable
    public init(
        name: String,
        cost: Int = 1,
        dynamicCost: (@Sendable (State) -> Int)? = nil,
        minimumCost: Int? = nil,
        preconditions: State.Conditions,
        effects: State.Effects,
        childrenFor: @escaping @Sendable (State) -> [GOAPTask<Primitive>],
        subGoal: @escaping @Sendable (State) -> State.Conditions
    ) {
        self.init(
            name: name,
            cost: cost,
            dynamicCost: dynamicCost,
            minimumCost: minimumCost,
            preconditions: preconditions,
            effects: effects,
            childrenFor: childrenFor,
            fixedChildren: nil,
            subGoal: subGoal
        )
    }

    /// Every initializer comes here. `fixedChildren` is the list
    /// `childrenFor` returns in every state, or `nil` when it has none.
    ///
    /// The initializers are inlinable, this one included: one that is
    /// given a list numbers its children, and compiled for the caller's
    /// own action type that is a third of what it costs as code that
    /// works for any.
    @inlinable
    init(
        name: String,
        cost: Int,
        dynamicCost: (@Sendable (State) -> Int)?,
        minimumCost: Int?,
        preconditions: State.Conditions,
        effects: State.Effects,
        childrenFor: @escaping @Sendable (State) -> [GOAPTask<Primitive>],
        fixedChildren: [GOAPIndexedTask<Primitive>]?,
        subGoal: @escaping @Sendable (State) -> State.Conditions
    ) {
        if let minimumCost,
           let problem = Self.boundViolation(
               name: name, cost: cost, minimumCost: minimumCost,
               hasDynamicCost: dynamicCost != nil
           ) {
            preconditionFailure(problem)
        }
        self.name = name
        self.cost = cost
        self.minimumCost = minimumCost ?? (dynamicCost == nil ? cost : 0)
        self.preconditions = preconditions
        self.effects = effects
        self.parts = Parts(
            resolveCost: dynamicCost, resolveChildren: childrenFor, resolveSubGoal: subGoal,
            fixedChildren: fixedChildren
        )
    }

    /// Creates a sub-planner with a fixed set of children and an explicit
    /// sub-goal. Works with any `WorldState`.
    @inlinable
    public init(
        name: String,
        cost: Int = 1,
        dynamicCost: (@Sendable (State) -> Int)? = nil,
        minimumCost: Int? = nil,
        preconditions: State.Conditions,
        effects: State.Effects,
        children: [GOAPTask<Primitive>],
        subGoal: @escaping @Sendable (State) -> State.Conditions
    ) {
        self.init(
            name: name,
            cost: cost,
            dynamicCost: dynamicCost,
            minimumCost: minimumCost,
            preconditions: preconditions,
            effects: effects,
            childrenFor: { _ in children },
            fixedChildren: GOAPIndexedTask.numbering(children),
            subGoal: subGoal
        )
    }

    /// Wraps a composite whose sub-actions are already tasks, keeping its
    /// name, costs, cost bound, conditions, sub-actions and sub-goal.
    @inlinable
    public init<Composite: GOAPCompositeAction>(_ composite: Composite)
    where Composite.SubAction == GOAPTask<Primitive> {
        self.init(
            name: composite.name,
            cost: composite.cost,
            dynamicCost: { composite.cost(in: $0) },
            minimumCost: Swift.max(0, composite.minimumCost),
            preconditions: composite.preconditions,
            effects: composite.effects,
            childrenFor: { composite.subActions(in: $0) },
            subGoal: { composite.subGoal(from: $0) }
        )
    }

    /// Wraps a composite whose sub-actions are all primitives, keeping its
    /// name, costs, cost bound, conditions, sub-actions and sub-goal.
    @inlinable
    public init<Composite: GOAPCompositeAction>(_ composite: Composite)
    where Composite.SubAction == Primitive {
        self.init(
            name: composite.name,
            cost: composite.cost,
            dynamicCost: { composite.cost(in: $0) },
            minimumCost: Swift.max(0, composite.minimumCost),
            preconditions: composite.preconditions,
            effects: composite.effects,
            childrenFor: { composite.subActions(in: $0).map { .primitive($0) } },
            subGoal: { composite.subGoal(from: $0) }
        )
    }

    @inlinable
    public func cost(in state: State) -> Int {
        parts.resolveCost?(state) ?? cost
    }

    /// What is wrong with `minimumCost` as the bound of a sub-planner with
    /// this `cost`, or `nil` when it can be true: not negative, and not above
    /// a cost that never changes.
    @usableFromInline
    static func boundViolation(
        name: String,
        cost: Int,
        minimumCost: Int,
        hasDynamicCost: Bool
    ) -> String? {
        if minimumCost < 0 {
            return "sub-planner '\(name)' declares a negative minimumCost (\(minimumCost))"
        }
        if !hasDynamicCost && minimumCost > cost {
            return "sub-planner '\(name)' declares a minimumCost of \(minimumCost), above its fixed cost of \(cost)"
        }
        return nil
    }

    @inlinable
    public func subActions(in state: State) -> [GOAPTask<Primitive>] {
        parts.resolveChildren(state)
    }

    @inlinable
    public func subGoal(from state: State) -> State.Conditions {
        parts.resolveSubGoal(state)
    }

    /// A copy whose cost in a state is the cost of the primitives it expands
    /// into from there, found by expanding it with `planner`. Where it cannot
    /// be expanded, the copy keeps this sub-planner's own cost.
    ///
    /// With every composite at a level costed this way, the level compares
    /// real costs instead of declared ones. Each cost lookup runs a search of
    /// its own, once per state in which the level considers the sub-planner,
    /// so reserve it for small sub-hierarchies or wrap only the composites
    /// whose declared cost can't be trusted. Those searches do not go through
    /// a `GOAPSubPlanCache`; the expansion that follows them does.
    @inlinable
    public func withExpandedCost(
        using planner: GOAPPlanner<State>,
        maxDepth: Int = 16
    ) -> GOAPSubPlanner<Primitive> {
        let base = self
        return GOAPSubPlanner(
            name: name,
            cost: cost,
            dynamicCost: { state in
                let expansion = planner.planChildren(of: base, from: state, maxDepth: maxDepth)
                if case .success(let plan) = expansion {
                    return plan.flattened.totalCost
                }
                return base.cost(in: state)
            },
            // A sub-plan can be empty where the sub-goal already holds.
            minimumCost: 0,
            preconditions: preconditions,
            effects: effects,
            childrenFor: resolveChildren,
            fixedChildren: fixedChildren,
            subGoal: resolveSubGoal
        )
    }
}

extension GOAPSubPlanner where Primitive.State: PinnableWorldState {
    /// Creates a sub-planner with a fixed set of children whose sub-plan aims
    /// at its own `effects`, pinned to the values they produce in the state
    /// the sub-planner starts in.
    @inlinable
    public init(
        name: String,
        cost: Int = 1,
        dynamicCost: (@Sendable (State) -> Int)? = nil,
        minimumCost: Int? = nil,
        preconditions: State.Conditions,
        effects: State.Effects,
        children: [GOAPTask<Primitive>]
    ) {
        self.init(
            name: name,
            cost: cost,
            dynamicCost: dynamicCost,
            minimumCost: minimumCost,
            preconditions: preconditions,
            effects: effects,
            childrenFor: { _ in children },
            fixedChildren: GOAPIndexedTask.numbering(children),
            subGoal: { $0.applying(effects).conditions(pinning: effects) }
        )
    }

    /// Creates a sub-planner whose children are generated per state and whose
    /// sub-plan aims at its own pinned `effects`.
    @inlinable
    public init(
        name: String,
        cost: Int = 1,
        dynamicCost: (@Sendable (State) -> Int)? = nil,
        minimumCost: Int? = nil,
        preconditions: State.Conditions,
        effects: State.Effects,
        childrenFor: @escaping @Sendable (State) -> [GOAPTask<Primitive>]
    ) {
        self.init(
            name: name,
            cost: cost,
            dynamicCost: dynamicCost,
            minimumCost: minimumCost,
            preconditions: preconditions,
            effects: effects,
            childrenFor: childrenFor,
            subGoal: { $0.applying(effects).conditions(pinning: effects) }
        )
    }
}

/// A node of a hierarchical action set: either an executable `Primitive` or a
/// `GOAPSubPlanner` that expands into more tasks. Every task is a `GOAPAction`,
/// so primitives and sub-planners can be planned over together.
public enum GOAPTask<Primitive: GOAPAction>: GOAPAction, Sendable {
    public typealias State = Primitive.State

    case primitive(Primitive)
    case subPlanner(GOAPSubPlanner<Primitive>)

    @inlinable
    public var name: String {
        switch self {
        case .primitive(let action):  return action.name
        case .subPlanner(let planner): return planner.name
        }
    }

    @inlinable
    public var cost: Int {
        switch self {
        case .primitive(let action):  return action.cost
        case .subPlanner(let planner): return planner.cost
        }
    }

    @inlinable
    public var preconditions: State.Conditions {
        switch self {
        case .primitive(let action):  return action.preconditions
        case .subPlanner(let planner): return planner.preconditions
        }
    }

    @inlinable
    public var effects: State.Effects {
        switch self {
        case .primitive(let action):  return action.effects
        case .subPlanner(let planner): return planner.effects
        }
    }

    @inlinable
    public func cost(in state: State) -> Int {
        switch self {
        case .primitive(let action):  return action.cost(in: state)
        case .subPlanner(let planner): return planner.cost(in: state)
        }
    }

    @inlinable
    public var minimumCost: Int {
        switch self {
        case .primitive(let action):  return action.minimumCost
        case .subPlanner(let planner): return planner.minimumCost
        }
    }
}
