/// A goal-oriented planner that finds the cheapest action sequence taking a
/// start state to a state satisfying a goal.
///
/// The planner runs A* over states. Each action defines a transition: it is
/// applicable when its preconditions hold, and produces a new state via its
/// effects. The cost of a plan is the sum of action costs.
///
/// The "unsatisfied facts" heuristic used by `WorldState` types in this
/// package is fast and works well in practice, but is not strictly admissible
/// when one action can resolve multiple facts at once. In that case A* may
/// return a non-optimal plan; for typical game scenarios this is the standard
/// trade-off and the resulting plans are still sensible.
public struct GOAPPlanner<State: WorldState>: Sendable {
    /// Cap on the number of states expanded before the planner gives up. This
    /// prevents pathological search trees from running forever.
    public var maxNodes: Int

    public init(maxNodes: Int = 10_000) {
        self.maxNodes = maxNodes
    }

    /// The cheapest plan from `start` that satisfies `goal`, or `nil` if no
    /// plan exists within `maxNodes` expansions. The returned `GOAPPlan`
    /// contains both the action sequence and the trajectory of intermediate
    /// states. An empty plan (`isEmpty == true`) means the start state already
    /// satisfies the goal.
    public func plan<Action: GOAPAction>(
        from start: State,
        goal: State.Conditions,
        actions: [Action]
    ) -> GOAPPlan<Action>? where Action.State == State {
        plan(from: start, goal: goal, actionsFor: { _ in actions })
    }

    /// Same as `plan(from:goal:actions:)`, but actions are generated per-state
    /// by a closure. Use this when the set of applicable actions depends on
    /// the world — e.g. "go to room X" should yield a different action per
    /// reachable room, or a long-lived agent might learn new actions over time.
    ///
    /// The closure is invoked on every node expansion. Keep it cheap; cache
    /// inside the closure if your generation logic is expensive.
    public func plan<Action: GOAPAction>(
        from start: State,
        goal: State.Conditions,
        actionsFor: (State) -> [Action]
    ) -> GOAPPlan<Action>? where Action.State == State {
        if case .found(let plan) = search(from: start, goal: goal, actionsFor: actionsFor) {
            return plan
        }
        return nil
    }

    /// The A* search behind every `plan` overload. Unlike `plan`, it tells a
    /// goal that cannot be reached apart from a search cut short by `maxNodes`.
    private func search<Action: GOAPAction>(
        from start: State,
        goal: State.Conditions,
        actionsFor: (State) -> [Action]
    ) -> GOAPSearchOutcome<Action> where Action.State == State {
        if start.satisfies(goal) {
            return .found(GOAPPlan(actions: [], states: [start]))
        }

        var gScore: [State: Int] = [start: 0]
        var cameFrom: [State: (predecessor: State, action: Action)] = [:]
        // Set of states already finalized via dequeue. A state can be reopened
        // if a successor relaxation later finds a strictly cheaper path to it,
        // which preserves correctness when the heuristic is inadmissible.
        var closed: Set<State> = []

        var frontier = PriorityQueue<State>()
        frontier.enqueue(start, priority: start.heuristicDistance(to: goal))

        var expansions = 0

        while let current = frontier.dequeue() {
            // Stale frontier entries get skipped here — we already finalized
            // this state (or a strictly cheaper path to it) on a prior dequeue.
            if closed.contains(current) { continue }
            closed.insert(current)

            if current.satisfies(goal) {
                let (acts, states) = reconstruct(target: current, cameFrom: cameFrom)
                return .found(GOAPPlan(actions: acts, states: states))
            }

            expansions += 1
            if expansions > maxNodes { return .limitReached }

            let currentG = gScore[current] ?? .max

            for action in actionsFor(current) {
                guard current.satisfies(action.preconditions) else { continue }
                let stepCost = action.cost(in: current)
                precondition(stepCost >= 0, "action '\(action.name)' has negative cost")

                let next = current.applying(action.effects)
                let tentativeG = currentG + stepCost

                if tentativeG < (gScore[next] ?? .max) {
                    gScore[next] = tentativeG
                    cameFrom[next] = (current, action)
                    // Reopen if we previously closed this state at a worse g.
                    closed.remove(next)
                    let f = tentativeG + next.heuristicDistance(to: goal)
                    frontier.enqueue(next, priority: f)
                }
            }
        }

        return .unreachable
    }

    /// Convenience overload that takes a `GOAPGoal`.
    public func plan<Action: GOAPAction>(
        from start: State,
        goal: GOAPGoal<State>,
        actions: [Action]
    ) -> GOAPPlan<Action>? where Action.State == State {
        plan(from: start, goal: goal.conditions, actions: actions)
    }

    /// Convenience overload combining `GOAPGoal` with a dynamic action source.
    public func plan<Action: GOAPAction>(
        from start: State,
        goal: GOAPGoal<State>,
        actionsFor: (State) -> [Action]
    ) -> GOAPPlan<Action>? where Action.State == State {
        plan(from: start, goal: goal.conditions, actionsFor: actionsFor)
    }

    /// Picks one goal from `goals` and returns it together with a plan that
    /// satisfies it. The selection rule is controlled by `selectingBy`.
    ///
    /// - `.priority` (default): try goals in descending `priority` and return
    ///   the first that has a plan. Cheap — at most one plan is computed per
    ///   goal until the first success.
    /// - `.maxUtility`: compute plans for every goal and return the one
    ///   maximising `priority - plan.totalCost`. More expensive (`O(goals)`
    ///   plans), but lets a cheap low-priority goal win over an expensive
    ///   high-priority one.
    public func plan<Action: GOAPAction>(
        from start: State,
        goals: [GOAPGoal<State>],
        actions: [Action],
        selectingBy strategy: GoalSelectionStrategy = .priority
    ) -> (goal: GOAPGoal<State>, plan: GOAPPlan<Action>)? where Action.State == State {
        switch strategy {
        case .priority:
            let ordered = goals.sorted { $0.priority > $1.priority }
            for goal in ordered {
                if let plan = plan(from: start, goal: goal.conditions, actions: actions) {
                    return (goal, plan)
                }
            }
            return nil

        case .maxUtility:
            var best: (goal: GOAPGoal<State>, plan: GOAPPlan<Action>)? = nil
            var bestScore: Int = .min
            for goal in goals {
                guard let plan = plan(from: start, goal: goal.conditions, actions: actions) else {
                    continue
                }
                let score = goal.priority - plan.totalCost
                if score > bestScore {
                    bestScore = score
                    best = (goal, plan)
                }
            }
            return best
        }
    }

    /// The plan that carries out `composite` when execution reaches it in
    /// `state`, or `nil` if it cannot be carried out there: its preconditions
    /// don't hold in `state`, or its sub-actions cannot reach its sub-goal.
    /// This is a plan over the composite's own `subActions(in:)`, towards
    /// `subGoal(from:)`.
    ///
    /// Use this for lazy refinement: plan the top level with the composite as
    /// an ordinary action, then call `refine` on each composite when the
    /// agent arrives at it, so the sub-plan starts from the real world. The
    /// returned actions can themselves be composite — refine those in turn
    /// when execution reaches them.
    public func refine<Composite: GOAPCompositeAction>(
        _ composite: Composite,
        from state: State
    ) -> GOAPPlan<Composite.SubAction>? where Composite.State == State {
        guard state.satisfies(composite.preconditions) else { return nil }
        return plan(
            from: state,
            goal: composite.subGoal(from: state),
            actionsFor: { composite.subActions(in: $0) }
        )
    }

    /// Plans over `tasks` and expands every sub-planner in the result, all the
    /// way down, before returning.
    ///
    /// Each level is planned with its sub-planners as ordinary actions, using
    /// their declared preconditions, effects and cost. The steps are then
    /// walked in the state the agent would actually be in: a sub-planner is
    /// expanded from that state towards `subGoal(from:)`, and the state its
    /// sub-plan reaches carries on to the next step.
    ///
    /// With `recovery: .none` (the default) each level is planned once, and a
    /// level whose plan doesn't survive expansion is rejected — see
    /// `GOAPHierarchyError`. With `.replan(maxAttempts:)` the rest of such a
    /// level is planned again from the state actually reached. Either way the
    /// result is deterministic. For worlds that change as the agent acts, plan
    /// the top level and use `refine` as execution reaches each sub-planner.
    ///
    /// `maxDepth` is the deepest level an expansion may reach; the top level
    /// is 0, so `maxDepth: 0` allows no expansion at all. `maxNodes` applies
    /// to each search separately — one per level, plus one per recovery
    /// attempt.
    public func planHierarchically<Primitive: GOAPAction>(
        from start: State,
        goal: State.Conditions,
        tasks: [GOAPTask<Primitive>],
        maxDepth: Int = 16,
        recovery: GOAPHierarchyRecovery = .none
    ) -> Result<GOAPHierarchicalPlan<Primitive>, GOAPHierarchyError>
    where Primitive.State == State {
        planHierarchically(
            from: start,
            goal: goal,
            tasksFor: { _ in tasks },
            maxDepth: maxDepth,
            recovery: recovery
        )
    }

    /// Same as `planHierarchically(from:goal:tasks:maxDepth:recovery:)`, but
    /// the top level's tasks are generated per state by a closure — the
    /// hierarchical counterpart of `plan(from:goal:actionsFor:)`.
    ///
    /// The closure is invoked on every node expansion of the top-level search
    /// and must return the same tasks, in the same order, each time it is
    /// asked about the same state.
    public func planHierarchically<Primitive: GOAPAction>(
        from start: State,
        goal: State.Conditions,
        tasksFor: (State) -> [GOAPTask<Primitive>],
        maxDepth: Int = 16,
        recovery: GOAPHierarchyRecovery = .none
    ) -> Result<GOAPHierarchicalPlan<Primitive>, GOAPHierarchyError>
    where Primitive.State == State {
        planLevel(
            from: start,
            goal: goal,
            tasksFor: tasksFor,
            owner: nil,
            depth: 0,
            maxDepth: maxDepth,
            recovery: recovery
        )
    }

    /// Picks one goal from `goals` and returns it with a fully expanded plan
    /// for it — the hierarchical counterpart of
    /// `plan(from:goals:actions:selectingBy:)`.
    ///
    /// - `.priority` (default): try goals in descending `priority` and return
    ///   the first whose hierarchy expands successfully.
    /// - `.maxUtility`: expand a plan for every goal and return the one
    ///   maximising `priority - flattened.totalCost`, the cost of the
    ///   primitives actually executed.
    ///
    /// If no goal can be planned, the failure is that of the highest-priority
    /// goal, or `.noPlan` when `goals` is empty.
    public func planHierarchically<Primitive: GOAPAction>(
        from start: State,
        goals: [GOAPGoal<State>],
        tasks: [GOAPTask<Primitive>],
        selectingBy strategy: GoalSelectionStrategy = .priority,
        maxDepth: Int = 16,
        recovery: GOAPHierarchyRecovery = .none
    ) -> Result<(goal: GOAPGoal<State>, plan: GOAPHierarchicalPlan<Primitive>), GOAPHierarchyError>
    where Primitive.State == State {
        var best: (goal: GOAPGoal<State>, plan: GOAPHierarchicalPlan<Primitive>)? = nil
        var bestScore: Int = .min
        var firstFailure: GOAPHierarchyError? = nil

        for goal in goals.sorted(by: { $0.priority > $1.priority }) {
            let result = planHierarchically(
                from: start,
                goal: goal.conditions,
                tasks: tasks,
                maxDepth: maxDepth,
                recovery: recovery
            )
            switch result {
            case .success(let plan):
                switch strategy {
                case .priority:
                    return .success((goal, plan))
                case .maxUtility:
                    let score = goal.priority - plan.flattened.totalCost
                    if score > bestScore {
                        bestScore = score
                        best = (goal, plan)
                    }
                }
            case .failure(let error):
                if firstFailure == nil { firstFailure = error }
            }
        }

        if let best { return .success(best) }
        return .failure(firstFailure ?? .noPlan)
    }

    /// Plans one level of a hierarchy and expands its sub-planners. `owner` is
    /// the sub-planner this level belongs to, or `nil` at the top.
    private func planLevel<Primitive: GOAPAction>(
        from start: State,
        goal: State.Conditions,
        tasksFor: (State) -> [GOAPTask<Primitive>],
        owner: String?,
        depth: Int,
        maxDepth: Int,
        recovery: GOAPHierarchyRecovery
    ) -> Result<GOAPHierarchicalPlan<Primitive>, GOAPHierarchyError>
    where Primitive.State == State {
        // Sub-planners that failed to expand, by the state they failed in.
        // A recovery search leaves them out at exactly that state.
        var excluded: [State: Set<Int>] = [:]

        func searchLevel(from state: State) -> GOAPSearchOutcome<GOAPIndexedTask<Primitive>> {
            search(from: state, goal: goal, actionsFor: { node in
                let skip = excluded[node]
                var offered: [GOAPIndexedTask<Primitive>] = []
                for (index, task) in tasksFor(node).enumerated() where skip?.contains(index) != true {
                    offered.append(GOAPIndexedTask(index: index, task: task))
                }
                return offered
            })
        }

        // `pending` is the plan currently being walked; `cursor` the next step
        // of it. `segmentStart` is where `pending` begins in `states`.
        var pending: [GOAPIndexedTask<Primitive>]
        switch searchLevel(from: start) {
        case .found(let levelPlan):
            pending = levelPlan.actions
        case .unreachable:
            if let owner {
                return .failure(.refinementFailed(subPlanner: owner, depth: depth))
            }
            return .failure(.noPlan)
        case .limitReached:
            return .failure(.nodeLimitReached(subPlanner: owner, depth: depth))
        }

        var steps: [GOAPHierarchicalPlan<Primitive>.Step] = []
        var states: [State] = [start]
        var actual = start
        var cursor = 0
        var segmentStart = 0
        var attemptsLeft = recovery.attempts

        // The sub-planner whose expansion first left the walked part of
        // `pending` in a state the remaining steps, as declared, can't run
        // from. Falls back to the most recent expansion.
        func culprit() -> String {
            var latest = ""
            for expanded in 0..<cursor {
                guard case .subPlanner(let subPlanner) = pending[expanded].task else { continue }
                latest = subPlanner.name
                var state = states[segmentStart + expanded + 1]
                var holds = true
                for later in (expanded + 1)..<cursor {
                    let task = pending[later].task
                    guard state.satisfies(task.preconditions) else {
                        holds = false
                        break
                    }
                    state = state.applying(task.effects)
                }
                if holds {
                    holds = cursor < pending.count
                        ? state.satisfies(pending[cursor].task.preconditions)
                        : state.satisfies(goal)
                }
                if !holds { return subPlanner.name }
            }
            return latest
        }

        while true {
            let failure: GOAPHierarchyError
            var failedTask: Int? = nil

            if cursor == pending.count {
                if actual.satisfies(goal) { break }
                failure = .inconsistent(after: culprit(), depth: depth)
            } else if !actual.satisfies(pending[cursor].task.preconditions) {
                failure = .inconsistent(after: culprit(), depth: depth)
            } else {
                switch pending[cursor].task {
                case .primitive(let action):
                    actual = actual.applying(action.effects)
                    steps.append(.primitive(action))
                    states.append(actual)
                    cursor += 1
                    continue
                case .subPlanner(let subPlanner):
                    let expansion: Result<GOAPHierarchicalPlan<Primitive>, GOAPHierarchyError>
                    if depth + 1 > maxDepth {
                        expansion = .failure(.depthExceeded(subPlanner: subPlanner.name))
                    } else {
                        expansion = planLevel(
                            from: actual,
                            goal: subPlanner.subGoal(from: actual),
                            tasksFor: { subPlanner.subActions(in: $0) },
                            owner: subPlanner.name,
                            depth: depth + 1,
                            maxDepth: maxDepth,
                            recovery: recovery
                        )
                    }
                    switch expansion {
                    case .success(let subPlan):
                        actual = subPlan.states[subPlan.states.count - 1]
                        steps.append(.subPlan(subPlanner, subPlan))
                        states.append(actual)
                        cursor += 1
                        continue
                    case .failure(let error):
                        failure = error
                        failedTask = pending[cursor].index
                    }
                }
            }

            // The level's plan doesn't work from here. Plan the rest again
            // from the state actually reached, or give up.
            guard attemptsLeft > 0 else { return .failure(failure) }
            attemptsLeft -= 1
            if let failedTask {
                excluded[actual, default: []].insert(failedTask)
            }
            guard case .found(let rest) = searchLevel(from: actual) else {
                return .failure(failure)
            }
            pending = rest.actions
            cursor = 0
            segmentStart = states.count - 1
        }

        return .success(GOAPHierarchicalPlan(steps: steps, states: states))
    }

    private func reconstruct<Action: GOAPAction>(
        target: State,
        cameFrom: [State: (predecessor: State, action: Action)]
    ) -> (actions: [Action], states: [State]) where Action.State == State {
        var actions: [Action] = []
        var states: [State] = [target]
        var node = target
        while let prev = cameFrom[node] {
            actions.append(prev.action)
            states.append(prev.predecessor)
            node = prev.predecessor
        }
        return (actions.reversed(), states.reversed())
    }
}

/// How one A* search ended.
private enum GOAPSearchOutcome<Action: GOAPAction> {
    case found(GOAPPlan<Action>)
    /// Every reachable state was examined; none satisfies the goal.
    case unreachable
    /// The search stopped at `maxNodes` expansions with states left to try.
    case limitReached
}

/// A task tagged with its position in the list its level offered for a state,
/// so one particular sub-planner can be left out of a recovery search.
private struct GOAPIndexedTask<Primitive: GOAPAction>: GOAPAction {
    typealias State = Primitive.State

    let index: Int
    let task: GOAPTask<Primitive>

    var name: String { task.name }
    var cost: Int { task.cost }
    var preconditions: State.Conditions { task.preconditions }
    var effects: State.Effects { task.effects }

    func cost(in state: State) -> Int { task.cost(in: state) }
}
