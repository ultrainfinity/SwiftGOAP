/// A plan returned by `GOAPPlanner`.
///
/// Carries the action sequence together with the trajectory of intermediate
/// states (`states[0]` is the start; `states.last` satisfies the goal). Total
/// cost is computed lazily from the actions.
///
/// An empty plan (`actions.isEmpty == true`) means the start state already
/// satisfied the goal — no action is needed.
public struct GOAPPlan<Action: GOAPAction>: Sendable {
    /// The ordered actions to execute, from first to last.
    public let actions: [Action]

    /// The sequence of states the agent moves through. `states[0]` is the
    /// start; `states[i+1] == states[i].applying(actions[i].effects)`. Length
    /// equals `actions.count + 1`. For an empty plan, contains the start state.
    public let states: [Action.State]

    /// Sum of the action costs, evaluated in the state each action would run
    /// in. For actions that override `cost(in:)` this respects context; for
    /// plain actions it matches the sum of static `cost` values.
    @inlinable
    public var totalCost: Int {
        var total = 0
        for (i, action) in actions.enumerated() {
            total += action.cost(in: states[i])
        }
        return total
    }

    /// Number of actions in the plan.
    @inlinable public var count: Int { actions.count }

    /// Whether the plan contains no actions (start already satisfied the goal).
    @inlinable public var isEmpty: Bool { actions.isEmpty }

    @inlinable
    public init(actions: [Action], states: [Action.State]) {
        precondition(
            states.count == actions.count + 1,
            "GOAPPlan: states.count must equal actions.count + 1"
        )
        self.actions = actions
        self.states = states
    }
}

// MARK: - Following a plan

extension GOAPPlan {
    /// Where to pick this plan up when the world is in `state`: the index of
    /// the first action that is still needed to reach `goal`.
    ///
    /// The rest of the plan from that index, carried out from `state`, has
    /// every precondition met and ends in a state that satisfies `goal`. Of
    /// all the places that is true for, this is the latest, so nothing the
    /// world has already delivered is done again. The result is
    ///
    /// - an index into `actions` while there is work left;
    /// - `count` when `state` already satisfies `goal`;
    /// - `nil` when no remainder of the plan leads from `state` to `goal` —
    ///   the plan no longer fits the world and it is time to plan again.
    ///
    /// Call it with the state as observed, not with the state the plan
    /// predicted: an action counts as done when the world shows it, whoever
    /// did the work. That makes the index move forward as actions complete,
    /// jump ahead when the world gets there by itself, and fall back when
    /// progress is undone. Relative effects are handled too: a plan of three
    /// `drink` actions resumes at the second once one drink's worth is there.
    ///
    /// Only `satisfies` and `applying` are used, so this works with any
    /// `WorldState`, and no search runs. Each candidate index has the rest of
    /// the plan replayed from `state` until a precondition fails, so the cost
    /// depends on how soon that happens:
    ///
    /// - where each action needs what the one before it delivers, a remainder
    ///   started too late fails on its first action, and the whole call takes
    ///   a number of calls proportional to `count`;
    /// - where later actions can already run in `state` — a plan that repeats
    ///   one action with a relative effect is the plain case — every remainder
    ///   runs to its end, up to `count² / 2` calls of each kind.
    ///
    /// A remainder has to start from `state` itself, so the replays share no
    /// work: one pass over the plan cannot answer for all of them. Plans of a
    /// dozen steps cost microseconds either way; for a plan of hundreds of
    /// repeated steps, call this when the observed state changes, not on
    /// every frame.
    ///
    /// `state` has to hold every fact the remaining effects touch — the same
    /// contract as planning from it. A `RichWorldState` in which a fact an
    /// `.add` or `.subtract` reaches is unknown stops the program rather than
    /// giving `nil`.
    @inlinable
    public func resumeIndex(from state: Action.State, goal: Action.State.Conditions) -> Int? {
        var index = actions.count
        while index >= 0 {
            if remainder(from: index, reaches: goal, startingIn: state) { return index }
            index -= 1
        }
        return nil
    }

    /// Convenience overload that takes a `GOAPGoal`.
    @inlinable
    public func resumeIndex(from state: Action.State, goal: GOAPGoal<Action.State>) -> Int? {
        resumeIndex(from: state, goal: goal.conditions)
    }

    /// The actions from `index` on as a plan of their own, with the states
    /// they lead through when started in `state`. `nil` when one of them finds
    /// its preconditions unmet on the way.
    ///
    /// The plan's own `states` describe the world as it was predicted when the
    /// plan was made. Replaying from the state actually observed gives the
    /// trajectory, and through `totalCost` the cost, of what is really left.
    /// Whether the replayed plan still reaches a goal is a separate question:
    /// ask `resumeIndex(from:goal:)`.
    ///
    /// `index` may be anything from 0 to `count`; at `count` the result is an
    /// empty plan that starts and ends in `state`.
    @inlinable
    public func replayed(from state: Action.State, startingAt index: Int = 0) -> GOAPPlan<Action>? {
        precondition(
            index >= 0 && index <= actions.count,
            "GOAPPlan.replayed: index \(index) is outside 0...\(actions.count)"
        )
        var trajectory: [Action.State] = [state]
        var current = state
        for action in actions[index...] {
            guard current.satisfies(action.preconditions) else { return nil }
            current = current.applying(action.effects)
            trajectory.append(current)
        }
        return GOAPPlan(actions: Array(actions[index...]), states: trajectory)
    }

    /// Whether the actions from `index` on, carried out from `state`, have
    /// their preconditions met and end in a state satisfying `goal`.
    @inlinable
    func remainder(
        from index: Int,
        reaches goal: Action.State.Conditions,
        startingIn state: Action.State
    ) -> Bool {
        var current = state
        for action in actions[index...] {
            guard current.satisfies(action.preconditions) else { return false }
            current = current.applying(action.effects)
        }
        return current.satisfies(goal)
    }
}

/// A plan whose steps may be sub-plans, returned by
/// `GOAPPlanner.planHierarchically`.
///
/// Each step is either a primitive action or a `GOAPSubPlanner` together with
/// the plan it was expanded into. Sub-plans are plans in their own right, so
/// the structure mirrors the hierarchy of the task set. `flattened` collapses
/// it into the executable sequence.
public struct GOAPHierarchicalPlan<Primitive: GOAPAction>: Sendable {
    /// One step of a plan level.
    public indirect enum Step: Sendable {
        /// An executable action.
        case primitive(Primitive)
        /// A sub-planner and the plan it expanded into.
        case subPlan(GOAPSubPlanner<Primitive>, GOAPHierarchicalPlan<Primitive>)
    }

    /// Steps at this level, in execution order.
    public let steps: [Step]

    /// Actual states at this level: `states[0]` is the start, `states[i + 1]`
    /// the state after `steps[i]` (after a sub-plan — the state its primitives
    /// actually reach). Length equals `steps.count + 1`.
    public let states: [Primitive.State]

    /// The executable primitives in order, with their trajectory. `totalCost`
    /// sums the costs of the primitives, not the costs declared by the
    /// sub-planners that were expanded into them.
    @inlinable
    public var flattened: GOAPPlan<Primitive> {
        var actions: [Primitive] = []
        var trajectory: [Primitive.State] = []
        // At least a step for every step of this level.
        actions.reserveCapacity(steps.count)
        trajectory.reserveCapacity(steps.count + 1)
        trajectory.append(states[0])
        for (i, step) in steps.enumerated() {
            switch step {
            case .primitive(let action):
                actions.append(action)
                trajectory.append(states[i + 1])
            case .subPlan(_, let plan):
                let inner = plan.flattened
                actions.append(contentsOf: inner.actions)
                trajectory.append(contentsOf: inner.states.dropFirst())
            }
        }
        return GOAPPlan(actions: actions, states: trajectory)
    }

    @inlinable
    public init(steps: [Step], states: [Primitive.State]) {
        precondition(
            states.count == steps.count + 1,
            "GOAPHierarchicalPlan: states.count must equal steps.count + 1"
        )
        self.steps = steps
        self.states = states
    }
}

/// Why `GOAPPlanner.planHierarchically` could not produce a plan.
public enum GOAPHierarchyError: Error, Equatable, Sendable {
    /// The top level has no plan to the goal.
    case noPlan
    /// No sub-plan exists for `subPlanner` from the state it was expanded in.
    /// `depth` is the level of the sub-plan; the top level is 0.
    case refinementFailed(subPlanner: String, depth: Int)
    /// A sub-plan left the level in a state its remaining steps can't run
    /// from: a later step's preconditions, or the level's goal, no longer
    /// hold. `after` names the sub-planner whose expansion first made the rest
    /// of the level unworkable — not necessarily the step right before the
    /// one that failed. `depth` is the level at which that was detected.
    case inconsistent(after: String, depth: Int)
    /// Expanding `subPlanner` would nest deeper than the allowed `maxDepth`.
    /// `depth` is the level its sub-plan would have been at — one past
    /// `maxDepth`, counted the way the other cases count it.
    case depthExceeded(subPlanner: String, depth: Int)
    /// A search gave up after `GOAPPlanner.maxNodes` expansions, so whether a
    /// plan exists is unknown — unlike `noPlan` and `refinementFailed`, which
    /// mean the search ran out of states. `subPlanner` is the sub-planner
    /// whose sub-plan was being searched, or `nil` at the top level; `depth`
    /// is the level of that search.
    case nodeLimitReached(subPlanner: String?, depth: Int)
    /// The time the planner was given for the call ran out — see
    /// `GOAPPlanner.timeBudget`. Whether a plan exists is unknown.
    /// `subPlanner` and `depth` say which search was running when it did.
    case timeLimitReached(subPlanner: String?, depth: Int)
    /// The planner was told to stop — see `GOAPPlanner.shouldStop` and
    /// `stopsWhenTaskIsCancelled`. Whether a plan exists is unknown.
    /// `subPlanner` and `depth` say which search was running when it was.
    case cancelled(subPlanner: String?, depth: Int)
}

/// What `GOAPPlanner.planHierarchically` does when a level's plan turns out
/// not to work once its sub-planners are expanded.
public enum GOAPHierarchyRecovery: Equatable, Sendable {
    /// Report the failure. Each level is planned exactly once.
    case none
    /// Re-plan the rest of the level from the state actually reached, up to
    /// `maxAttempts` times per level. A sub-planner that could not be expanded
    /// is left out of the new search at the state where it failed, so the
    /// level can route around it. When the attempts run out, or no other route
    /// exists, the failure that triggered the last attempt is reported.
    case replan(maxAttempts: Int)

    @inlinable
    var attempts: Int {
        switch self {
        case .none: return 0
        case .replan(let maxAttempts): return max(0, maxAttempts)
        }
    }
}
