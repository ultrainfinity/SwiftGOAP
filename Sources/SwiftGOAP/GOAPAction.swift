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
    public func cost(in state: State) -> Int { cost }
    public var minimumCost: Int { 0 }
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
    public var minimumCost: Int { cost }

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
    private let resolveCost: (@Sendable (State) -> Int)?
    private let resolveChildren: @Sendable (State) -> [GOAPTask<Primitive>]
    private let resolveSubGoal: @Sendable (State) -> State.Conditions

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
        self.resolveCost = dynamicCost
        self.preconditions = preconditions
        self.effects = effects
        self.resolveChildren = childrenFor
        self.resolveSubGoal = subGoal
    }

    /// Creates a sub-planner with a fixed set of children and an explicit
    /// sub-goal. Works with any `WorldState`.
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
            subGoal: subGoal
        )
    }

    /// Wraps a composite whose sub-actions are already tasks, keeping its
    /// name, costs, cost bound, conditions, sub-actions and sub-goal.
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

    public func cost(in state: State) -> Int {
        resolveCost?(state) ?? cost
    }

    /// What is wrong with `minimumCost` as the bound of a sub-planner with
    /// this `cost`, or `nil` when it can be true: not negative, and not above
    /// a cost that never changes.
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

    public func subActions(in state: State) -> [GOAPTask<Primitive>] {
        resolveChildren(state)
    }

    public func subGoal(from state: State) -> State.Conditions {
        resolveSubGoal(state)
    }

    /// A copy whose cost in a state is the cost of the primitives it expands
    /// into from there, found by expanding it with `planner`. Where it cannot
    /// be expanded, the copy keeps this sub-planner's own cost.
    ///
    /// With every composite at a level costed this way, the level compares
    /// real costs instead of declared ones. Each cost lookup runs a search of
    /// its own, once per state in which the level considers the sub-planner,
    /// so reserve it for small sub-hierarchies or wrap only the composites
    /// whose declared cost can't be trusted.
    ///
    /// With a `cache` the expansions behind the cost are cached, and shared
    /// with `planHierarchically` when it is given the same cache, the same
    /// planner and a `maxDepth` one greater: the search for a cost then also
    /// prepares the expansion that follows.
    public func withExpandedCost(
        using planner: GOAPPlanner<State>,
        maxDepth: Int = 16,
        cache: GOAPSubPlanCache<Primitive>? = nil
    ) -> GOAPSubPlanner<Primitive> {
        let base = self
        return GOAPSubPlanner(
            name: name,
            cost: cost,
            dynamicCost: { state in
                // Expanded as a step of a top level, so that the entries are
                // the ones a hierarchical plan with maxDepth + 1 looks up.
                let expansion = planner.expand(
                    base,
                    from: state,
                    depth: 1,
                    maxDepth: maxDepth + 1,
                    recovery: .none,
                    cache: cache
                )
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
            subGoal: resolveSubGoal
        )
    }
}

extension GOAPSubPlanner where Primitive.State: PinnableWorldState {
    /// Creates a sub-planner with a fixed set of children whose sub-plan aims
    /// at its own `effects`, pinned to the values they produce in the state
    /// the sub-planner starts in.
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
            subGoal: { $0.applying(effects).conditions(pinning: effects) }
        )
    }

    /// Creates a sub-planner whose children are generated per state and whose
    /// sub-plan aims at its own pinned `effects`.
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

    public var name: String {
        switch self {
        case .primitive(let action):  return action.name
        case .subPlanner(let planner): return planner.name
        }
    }

    public var cost: Int {
        switch self {
        case .primitive(let action):  return action.cost
        case .subPlanner(let planner): return planner.cost
        }
    }

    public var preconditions: State.Conditions {
        switch self {
        case .primitive(let action):  return action.preconditions
        case .subPlanner(let planner): return planner.preconditions
        }
    }

    public var effects: State.Effects {
        switch self {
        case .primitive(let action):  return action.effects
        case .subPlanner(let planner): return planner.effects
        }
    }

    public func cost(in state: State) -> Int {
        switch self {
        case .primitive(let action):  return action.cost(in: state)
        case .subPlanner(let planner): return planner.cost(in: state)
        }
    }

    public var minimumCost: Int {
        switch self {
        case .primitive(let action):  return action.minimumCost
        case .subPlanner(let planner): return planner.minimumCost
        }
    }
}
