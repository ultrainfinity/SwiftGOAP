/// `true` where `assert` is checked: a debug (`-Onone`) build. Read once.
let assertionsAreEnabled: Bool = {
    var enabled = false
    // The closure runs only where assertions are evaluated.
    assert({ enabled = true; return true }())
    return enabled
}()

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

    /// Whether a step that costs less than its action's `minimumCost` stops
    /// the search with a precondition failure. On where assertions are — a
    /// debug build — and off in a release build, where the search carries on
    /// with the cost the step reported. Internal so the tests can see the
    /// release behaviour from a debug build.
    @usableFromInline var trapsOnCostBelowMinimum = assertionsAreEnabled

    /// Whether `plan` turns away a goal the facts rule out without searching
    /// for it.
    ///
    /// Before searching over a fixed list of actions, `plan` asks the start
    /// state what its facts could come to hold through them — see
    /// `WorldState.reachability(with:)` — and if the goal cannot hold even
    /// of that, there is no plan and it returns `nil` at once. Asking costs
    /// about what expanding one state does, and saves the whole search
    /// wherever it applies: for a goal no action provides, that is every
    /// state the actions can reach. Choosing among goals asks once for all of
    /// them, and a `GOAPAgent` planning over a list of actions asks too.
    ///
    /// It changes no answer, only the work: a goal turned away is one a
    /// search would have found no plan for. Nor does it touch `search`, which
    /// always searches and reports what the search saw, or `actionsFor:`,
    /// whose actions are known only state by state, or a state type that
    /// works out no reachability. Set it to `false` to have `plan` search
    /// every time.
    public var checksReachability: Bool

    /// Asked now and then while a call searches — once for every 64 states
    /// expanded — and stops it when the answer is `true`: `plan` returns
    /// `nil`, `search` reports `.cancelled` with what it had found out by
    /// then, and `planHierarchically` fails with `.cancelled`. A call that
    /// chooses among goals returns what it had settled on before the stop,
    /// if anything. `nil`, the default, asks nothing and costs nothing.
    ///
    /// Use it to stop a search from outside: a flag another thread sets, a
    /// frame that has run out of time by a clock of your own. It is called
    /// on the thread that plans and has to be quick. A search that would
    /// have ended within 64 expansions may end before it is ever asked,
    /// except that a call asks once at its very first state.
    public var shouldStop: (@Sendable () -> Bool)?

    /// Whether a call stops, as for `shouldStop`, when the task it runs in
    /// has been cancelled. Off by default: a planner that is not told to
    /// watch does not ask.
    public var stopsWhenTaskIsCancelled = false

    /// The time one call may take, in what `timeBudgetClock` counts, or `nil`
    /// for no limit. Set through `setTimeBudget(_:clock:)` or `timeBudget`.
    @usableFromInline var timeBudgetTicks: UInt64?
    /// A clock that never goes back.
    @usableFromInline var timeBudgetClock: (@Sendable () -> UInt64)?

    public init(maxNodes: Int = 10_000) {
        self.maxNodes = maxNodes
        self.checksReachability = true
    }

    /// A planner with `checksReachability` as given.
    public init(maxNodes: Int = 10_000, checksReachability: Bool) {
        self.maxNodes = maxNodes
        self.checksReachability = checksReachability
    }

    /// Limits the time one call may take, by a clock of your own: `budget`
    /// is in whatever `clock` counts — nanoseconds, say — and `clock` has
    /// to be one that never goes back. `nil` removes the limit.
    ///
    /// The time runs from the moment `plan`, `search` or `planHierarchically`
    /// is called and covers everything the call does, every level of a
    /// hierarchy and every goal it chooses among. The clock is read at the
    /// start and then once for every 64 states expanded, so a call ends
    /// within about that many expansions of its time. When it runs out,
    /// `plan` returns `nil`, `search` reports `.timeLimitReached` with what
    /// it had found out by then, and `planHierarchically` fails with
    /// `.timeLimitReached`. A call that chooses among goals returns what it
    /// had settled on by then, if anything. No time at all — a budget of
    /// zero — is no search at all.
    ///
    /// Where `ContinuousClock` is available, `timeBudget` does this with a
    /// `Duration`.
    public mutating func setTimeBudget(_ budget: UInt64?, clock: @escaping @Sendable () -> UInt64) {
        timeBudgetTicks = budget
        timeBudgetClock = budget == nil ? nil : clock
    }

    /// The time one call may take, or `nil` for no limit: see
    /// `setTimeBudget(_:clock:)`, which this is with `ContinuousClock`. A
    /// budget set with a clock of your own reads here as that many
    /// nanoseconds.
    @available(macOS 13.0, iOS 16.0, tvOS 16.0, watchOS 9.0, *)
    public var timeBudget: Duration? {
        get { timeBudgetTicks.map { Duration.nanoseconds(Int64(clamping: $0)) } }
        set {
            guard let newValue else {
                timeBudgetTicks = nil
                timeBudgetClock = nil
                return
            }
            // In nanoseconds: none for a time that is not positive, and as
            // many as fit for one too long to count.
            let parts = newValue.components
            var nanoseconds: Int64 = 0
            if newValue > .zero {
                let (whole, tooMany) = parts.seconds.multipliedReportingOverflow(by: 1_000_000_000)
                let (sum, tooMuch) = whole.addingReportingOverflow(parts.attoseconds / 1_000_000_000)
                nanoseconds = tooMany || tooMuch ? .max : sum
            }
            let origin = ContinuousClock.now
            setTimeBudget(UInt64(clamping: nanoseconds)) {
                let elapsed = (ContinuousClock.now - origin).components
                return UInt64(clamping: elapsed.seconds) &* 1_000_000_000 &+ UInt64(clamping: elapsed.attoseconds / 1_000_000_000)
            }
        }
    }

    /// What can cut this call short, as of now: the time, if there is a
    /// budget, starts here.
    @inlinable
    func makeStop() -> GOAPSearchStop {
        if timeBudgetTicks == nil && shouldStop == nil && !stopsWhenTaskIsCancelled { return GOAPSearchStop() }
        return GOAPSearchStop(
            budget: timeBudgetTicks, clock: timeBudgetClock, shouldStop: shouldStop,
            watchesTask: stopsWhenTaskIsCancelled
        )
    }

    /// A stop made by `makeStop()` earlier in the same call, taken up again.
    @inlinable
    func resumeStop(deadline: UInt64, countdown: Int, reason: GOAPSearchFailure?) -> GOAPSearchStop {
        GOAPSearchStop(
            deadline: deadline, countdown: countdown, reason: reason,
            clock: timeBudgetTicks == nil ? nil : timeBudgetClock, shouldStop: shouldStop,
            watchesTask: stopsWhenTaskIsCancelled
        )
    }

    /// The cheapest plan from `start` that satisfies `goal`, or `nil` if no
    /// plan exists within `maxNodes` expansions. The returned `GOAPPlan`
    /// contains both the action sequence and the trajectory of intermediate
    /// states. An empty plan (`isEmpty == true`) means the start state already
    /// satisfies the goal.
    ///
    /// `nil` does not say why there is no plan. Call `search(from:goal:actions:)`
    /// with the same arguments to find out.
    @inlinable
    public func plan<Action: GOAPAction>(
        from start: State,
        goal: State.Conditions,
        actions: [Action]
    ) -> GOAPPlan<Action>? where Action.State == State {
        if isRuledOut(goal, from: start, actions: actions) { return nil }
        var stop = makeStop()
        return runSearch(
            from: start, goal: goal, fixed: actions, actionsFor: { _ in [] }, trackingActions: false, stop: &stop
        ).plan
    }

    /// Same as `plan(from:goal:actions:)`, but actions are generated per-state
    /// by a closure. Use this when the set of applicable actions depends on
    /// the world — e.g. "go to room X" should yield a different action per
    /// reachable room, or a long-lived agent might learn new actions over time.
    ///
    /// The closure is invoked on every node expansion. Keep it cheap; cache
    /// inside the closure if your generation logic is expensive. An array it
    /// returns is kept until the search ends if any action in it led
    /// somewhere new; the actions themselves are not copied.
    @inlinable
    public func plan<Action: GOAPAction>(
        from start: State,
        goal: State.Conditions,
        actionsFor: (State) -> [Action]
    ) -> GOAPPlan<Action>? where Action.State == State {
        var stop = makeStop()
        return runSearch(from: start, goal: goal, actionsFor: actionsFor, trackingActions: false, stop: &stop).plan
    }

    /// Runs the same search as `plan(from:goal:actions:)` and reports
    /// everything it found out: the plan or the reason there is none, how much
    /// work the search did, how near the goal the actions can get, and which
    /// actions never became applicable. See `GOAPSearchReport`.
    ///
    /// Use it while building a domain, or when `plan` returns `nil` and you
    /// need to know whether to raise `maxNodes` or fix the actions. It finds
    /// the same plan as `plan` and, given the actions as an array, takes
    /// about as long — except for a goal `plan` turns away without a search
    /// (see `checksReachability`): `search` always searches, since what the
    /// search saw is what it is asked for.
    @inlinable
    public func search<Action: GOAPAction>(
        from start: State,
        goal: State.Conditions,
        actions: [Action]
    ) -> GOAPSearchReport<Action> where Action.State == State {
        var stop = makeStop()
        return runSearch(
            from: start, goal: goal, fixed: actions, actionsFor: { _ in [] }, trackingActions: true, stop: &stop
        )
    }

    /// As `search(from:goal:actions:)`, but for a goal the facts rule out
    /// the report is made without a search: `.unreachable`, nothing
    /// expanded, and the start as the closest the actions get. This is what
    /// a `GOAPAgent` asks, which wants an answer on every update and keeps
    /// the report only to show.
    @inlinable
    func searchUnlessRuledOut<Action: GOAPAction>(
        from start: State,
        goal: State.Conditions,
        actions: [Action],
        stop: inout GOAPSearchStop
    ) -> GOAPSearchReport<Action> where Action.State == State {
        if checksReachability, let reachability = start.reachability(with: actions),
           !State.mayHold(goal, in: reachability), !start.satisfies(goal) {
            return Self.ruledOut(goal, from: start, by: reachability, actions: actions)
        }
        return runSearch(
            from: start, goal: goal, fixed: actions, actionsFor: { _ in [] }, trackingActions: true, stop: &stop
        )
    }

    /// Whether `goal` needs no search to be known out of reach: it could not
    /// hold even if every action's effects only ever added to what the facts
    /// can be. Only a fixed list of actions can be gone through beforehand.
    @inlinable
    func isRuledOut<Action: GOAPAction>(
        _ goal: State.Conditions,
        from start: State,
        actions: [Action]
    ) -> Bool where Action.State == State {
        guard checksReachability, let reachability = start.reachability(with: actions) else { return false }
        // A goal that holds already is an empty plan, whatever else is said.
        return !State.mayHold(goal, in: reachability) && !start.satisfies(goal)
    }

    /// Same as `search(from:goal:actions:)`, with actions generated per state.
    ///
    /// Actions from a closure can only be told apart by name, so this reads
    /// and hashes the name of every action offered in every state expanded.
    /// `plan(from:goal:actionsFor:)` does not; prefer it where the report is
    /// not needed.
    @inlinable
    public func search<Action: GOAPAction>(
        from start: State,
        goal: State.Conditions,
        actionsFor: (State) -> [Action]
    ) -> GOAPSearchReport<Action> where Action.State == State {
        var stop = makeStop()
        return runSearch(from: start, goal: goal, actionsFor: actionsFor, trackingActions: true, stop: &stop)
    }

    /// Convenience overload of `search` that takes a `GOAPGoal`.
    @inlinable
    public func search<Action: GOAPAction>(
        from start: State,
        goal: GOAPGoal<State>,
        actions: [Action]
    ) -> GOAPSearchReport<Action> where Action.State == State {
        search(from: start, goal: goal.conditions, actions: actions)
    }

    /// Convenience overload of `search` combining `GOAPGoal` with a dynamic
    /// action source.
    @inlinable
    public func search<Action: GOAPAction>(
        from start: State,
        goal: GOAPGoal<State>,
        actionsFor: (State) -> [Action]
    ) -> GOAPSearchReport<Action> where Action.State == State {
        search(from: start, goal: goal.conditions, actionsFor: actionsFor)
    }

    /// The A* search behind every `plan` and `search` overload.
    ///
    /// The counters and the closest-state bookkeeping cost a few integer
    /// operations per generated state, so they are always on. Noting which
    /// actions ever applied happens only when `trackingActions` is set. For
    /// a list that is the same in every state it is a flag an action. For
    /// actions from a closure it is the expensive part: they can only be
    /// told apart by name, so every action offered in every expanded state
    /// has its name read and hashed, once to note that it was offered and
    /// again when it applies.
    ///
    /// Every state reached gets a number, in the order reached, and
    /// `GOAPSearchTable` finds a state's number: a successor is hashed once
    /// and looked up once. What the search knows about a state is in its
    /// node, and the frontier holds numbers, not states.
    ///
    /// `fixed` is the list of actions when it is the same in every state;
    /// `actionsFor` is then not called.
    ///
    /// `stop` is what can cut the call this search belongs to short. It is
    /// counted down by one for every state expanded and looked at when it
    /// runs out, and once it has said stop, a search does not begin.
    @inlinable
    func runSearch<Action: GOAPAction>(
        from start: State,
        goal: State.Conditions,
        fixed: [Action]? = nil,
        actionsFor: (State) -> [Action],
        trackingActions: Bool,
        stop: inout GOAPSearchStop
    ) -> GOAPSearchReport<Action> where Action.State == State {
        if start.satisfies(goal) {
            let plan = GOAPPlan<Action>(actions: [], states: [start])
            return GOAPSearchReport(
                result: .success(plan),
                statistics: GOAPSearchStatistics(
                    expandedNodes: 0, generatedNodes: 0, reachedStates: 1,
                    reopenedNodes: 0, peakFrontier: 0
                ),
                closest: plan,
                remainingDistance: 0,
                inapplicableActions: []
            )
        }

        if let reason = stop.reason {
            return GOAPSearchReport(
                result: .failure(reason),
                statistics: GOAPSearchStatistics(
                    expandedNodes: 0, generatedNodes: 0, reachedStates: 1,
                    reopenedNodes: 0, peakFrontier: 0
                ),
                closest: GOAPPlan(actions: [], states: [start]),
                remainingDistance: start.heuristicDistance(to: goal),
                inapplicableActions: []
            )
        }

        // Every state reached, under a number; the start is 0.
        var table = GOAPSearchTable(start: start)
        defer { table.deallocate() }
        // The lists of actions nodes were offered. A node names the step
        // that reached it by a list and a place in it, so an action is copied
        // only into the plan. With `fixed` that is the one list there is.
        // A closure's lists are kept as they come, one for each expansion
        // that some node took a step from.
        var lists: [[Action]] = []

        let startDistance = start.heuristicDistance(to: goal)
        var frontier = PriorityQueue<Int>()
        frontier.heap.reserveCapacity(16)
        frontier.enqueue(0, priority: startDistance)

        var expanded = 0
        var generated = 0
        var reopened = 0
        var peakFrontier = 1

        // The reached state nearest the goal, for the report of a failed search.
        var nearest = 0
        var nearestDistance = startDistance
        var nearestCost = 0

        // Which actions ever applied, for `inapplicableActions`. A closure's
        // actions can only be told apart by name: the names in the order
        // first met, and those that applied. With `fixed` every expansion is
        // offered the same list, so it is kept by place — one flag an action —
        // and the names are read once, when the report is made.
        var offered: [String] = []
        var seen: Set<String> = []
        var applied: Set<String> = []
        var appliedPlaces: [Bool] = []
        if trackingActions, let fixed { appliedPlaces = Array(repeating: false, count: fixed.count) }

        func report(
            _ result: Result<GOAPPlan<Action>, GOAPSearchFailure>
        ) -> GOAPSearchReport<Action> {
            let closest: GOAPPlan<Action>
            let remaining: Int
            switch result {
            case .success(let plan):
                closest = plan
                remaining = 0
            case .failure:
                closest = Self.path(to: nearest, nodes: table.nodes, fixed: fixed, lists: lists)
                remaining = nearestDistance
            }
            return GOAPSearchReport(
                result: result,
                statistics: GOAPSearchStatistics(
                    expandedNodes: expanded,
                    generatedNodes: generated,
                    reachedStates: table.count,
                    reopenedNodes: reopened,
                    peakFrontier: peakFrontier
                ),
                closest: closest,
                remainingDistance: remaining,
                inapplicableActions: inapplicable()
            )
        }

        // The names of the actions offered that never applied, each once, in
        // the order first offered.
        func inapplicable() -> [String] {
            guard trackingActions, let fixed else { return offered.filter { !applied.contains($0) } }
            // Nothing was offered if nothing was expanded.
            guard expanded > 0 else { return [] }
            var appliedNames: Set<String> = []
            for place in fixed.indices where appliedPlaces[place] { appliedNames.insert(fixed[place].name) }
            var listed: Set<String> = []
            var names: [String] = []
            for action in fixed {
                let name = action.name
                if listed.insert(name).inserted && !appliedNames.contains(name) { names.append(name) }
            }
            return names
        }

        // Offers `current`, the state numbered `index` and reached at
        // `currentG`, every action of `actions`, and files the states they
        // lead to. Returns whether any was new or reached more cheaply.
        //
        // The list is handed in and only read: a search holds one reference
        // to the list it was given for as long as it runs and, in an
        // optimised build, takes no other (the language does not promise it;
        // the `threads` benchmarks show it). Taking one for each state
        // expanded was a count written at every expansion — by every thread
        // at once, where several threads search over one array of actions.
        let isFixed = fixed != nil
        func expand(
            _ current: State, at index: Int, cost currentG: Int, over actions: [Action], list: UInt32
        ) -> Bool {
            let parent = UInt32(truncatingIfNeeded: index)
            // Whether a node has taken a step from this list.
            var taken = false

            // By place, not `for action in actions`: that would copy every
            // action offered, and most are turned away on their preconditions.
            for position in actions.indices {
                let applies = current.satisfies(actions[position].preconditions)
                if trackingActions {
                    if isFixed {
                        if applies { appliedPlaces[position] = true }
                    } else {
                        let name = actions[position].name
                        if seen.insert(name).inserted { offered.append(name) }
                        if applies { applied.insert(name) }
                    }
                }
                guard applies else { continue }
                let stepCost = actions[position].cost(in: current)
                // Two integer compares on the way through; the message is
                // only built when a cost is actually out of bounds.
                if stepCost < 0 || stepCost < actions[position].minimumCost {
                    // A negative cost breaks the search itself, so it stops
                    // the program in release builds too. A cost below the
                    // declared bound does not: the search stays sound with
                    // the cost as reported, so only a debug build stops for it.
                    //
                    // This is a `precondition` in code compiled into the
                    // client, so a client built with `-Ounchecked` loses it,
                    // as it loses the standard library's. Stopping from code
                    // the client's flags cannot reach was tried and measured:
                    // a call here in place of the bare trap, even one taking
                    // no arguments, made a search 2–5% slower for everyone.
                    if stepCost < 0 || trapsOnCostBelowMinimum {
                        preconditionFailure(Self.costViolation(of: actions[position], cost: stepCost) ?? "")
                    }
                }

                let next = current.applying(actions[position].effects)
                let tentativeG = currentG + stepCost

                // The one hash and the one probe this successor costs.
                let tag = GOAPSearchTable<State>.tag(of: next)
                let found = table.find(next, tag: tag)
                let reached: Int
                let distance: Int
                if found < 0 {
                    // `Int.max` is the cost of a state not reached at all, so
                    // a path that costs that much does not reach one either.
                    if tentativeG == .max { continue }
                    reached = table.count
                    distance = next.heuristicDistance(to: goal)
                    // The last use of `next`: the state moves into its node.
                    table.append(
                        GOAPSearchNode(
                            state: next, cost: tentativeG, parent: parent, list: list, action: UInt32(position)
                        ),
                        tag: tag,
                        slot: -1 - found
                    )
                } else if tentativeG < table.nodes[found].cost {
                    reached = found
                    distance = next.heuristicDistance(to: goal)
                    // The state as this path makes it. It equals the one held,
                    // but a state type's `==` may leave something out, and the
                    // plan should show what its own steps produce.
                    table.nodes[found].state = next
                    table.nodes[found].cost = tentativeG
                    table.nodes[found].parent = parent
                    table.nodes[found].list = list
                    table.nodes[found].action = UInt32(position)
                    // Reopen if we previously closed this state at a worse g.
                    if table.nodes[found].isClosed {
                        table.nodes[found].isClosed = false
                        reopened += 1
                    }
                } else {
                    continue
                }

                taken = true
                frontier.enqueue(reached, priority: tentativeG + distance)

                generated += 1
                if frontier.count > peakFrontier { peakFrontier = frontier.count }
                if distance < nearestDistance
                    || (distance == nearestDistance && tentativeG < nearestCost) {
                    nearest = reached
                    nearestDistance = distance
                    nearestCost = tentativeG
                }
            }
            return taken
        }

        while let index = frontier.dequeue() {
            // Stale frontier entries get skipped here — we already finalized
            // this state (or a strictly cheaper path to it) on a prior dequeue.
            if table.nodes[index].isClosed { continue }
            table.nodes[index].isClosed = true

            let current = table.nodes[index].state
            if current.satisfies(goal) {
                return report(.success(Self.path(to: index, nodes: table.nodes, fixed: fixed, lists: lists)))
            }

            if expanded >= maxNodes { return report(.failure(.nodeLimitReached)) }
            stop.countdown &-= 1
            if stop.countdown <= 0, let reason = stop.look() { return report(.failure(reason)) }
            expanded += 1

            let currentG = table.nodes[index].cost
            if let fixed {
                _ = expand(current, at: index, cost: currentG, over: fixed, list: 0)
            } else {
                let actions = actionsFor(current)
                lists.append(actions)
                // Nothing refers to a list no step was taken from.
                if !expand(current, at: index, cost: currentG, over: actions, list: UInt32(lists.count - 1)) {
                    lists.removeLast()
                }
            }
        }

        return report(.failure(.unreachable))
    }

    /// Convenience overload that takes a `GOAPGoal`.
    @inlinable
    public func plan<Action: GOAPAction>(
        from start: State,
        goal: GOAPGoal<State>,
        actions: [Action]
    ) -> GOAPPlan<Action>? where Action.State == State {
        plan(from: start, goal: goal.conditions, actions: actions)
    }

    /// Convenience overload combining `GOAPGoal` with a dynamic action source.
    @inlinable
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
    /// - `.maxUtility`: return the goal maximising `priority - plan.totalCost`.
    ///   More expensive (up to one plan per goal), but lets a cheap
    ///   low-priority goal win over an expensive high-priority one. Among
    ///   equal scores the goal listed first in `goals` wins. Goals are
    ///   planned from the highest priority down, and one whose priority, less
    ///   the smallest `minimumCost` among `actions`, cannot beat the best
    ///   score so far is skipped without a search; the result is the same as
    ///   planning for every goal, whatever order `goals` is in. Any `Int` is
    ///   a valid priority: a score that would fall below `Int.min` stays
    ///   there.
    @inlinable
    public func plan<Action: GOAPAction>(
        from start: State,
        goals: [GOAPGoal<State>],
        actions: [Action],
        selectingBy strategy: GoalSelectionStrategy = .priority
    ) -> (goal: GOAPGoal<State>, plan: GOAPPlan<Action>)? where Action.State == State {
        // What the facts could come to hold depends on the start and the
        // actions, not on the goal: worked out once, it serves every goal.
        let reachability = checksReachability ? start.reachability(with: actions) : nil
        // One call, one allowance of time, whatever the number of goals.
        var stop = makeStop()
        func plan(for goal: GOAPGoal<State>) -> GOAPPlan<Action>? {
            if let reachability, !State.mayHold(goal.conditions, in: reachability), !start.satisfies(goal.conditions) {
                return nil
            }
            return runSearch(
                from: start, goal: goal.conditions, fixed: actions, actionsFor: { _ in [] },
                trackingActions: false, stop: &stop
            ).plan
        }

        switch strategy {
        case .priority:
            let ordered = goals.sorted { $0.priority > $1.priority }
            for goal in ordered {
                if let plan = plan(for: goal) {
                    return (goal, plan)
                }
            }
            return nil

        case .maxUtility:
            // A plan for a goal that doesn't hold yet takes at least one
            // action, so it costs at least what the cheapest action must.
            let leastStep = Swift.max(0, actions.map(\.minimumCost).min() ?? 0)

            // Highest priority first. No goal scores above its priority, so
            // the goals most likely to set a high bar are planned first and
            // the rest have the most to be skipped against. The goal chosen
            // does not depend on this order: among equal scores the one
            // listed first in `goals` wins, and position settles it below.
            let order = goals.indices.sorted {
                goals[$0].priority != goals[$1].priority
                    ? goals[$0].priority > goals[$1].priority
                    : $0 < $1
            }

            var best: (index: Int, score: Int, plan: GOAPPlan<Action>)? = nil
            for index in order {
                let goal = goals[index]
                if let leader = best {
                    // Every goal still to come has a priority no higher than
                    // this one's, and with it a score no higher.
                    if goal.priority < leader.score { break }
                    // The best this goal can score. One that cannot beat the
                    // leader — or can only tie from further down the list —
                    // is not worth a search: skipping it changes nothing.
                    let leastCost = leastStep > 0 && !start.satisfies(goal.conditions) ? leastStep : 0
                    let ceiling = goal.utility(afterPaying: leastCost)
                    if ceiling < leader.score || (ceiling == leader.score && index > leader.index) {
                        continue
                    }
                }
                guard let plan = plan(for: goal) else {
                    continue
                }
                let score = goal.utility(afterPaying: plan.totalCost)
                if let leader = best,
                   score < leader.score || (score == leader.score && index > leader.index) {
                    continue
                }
                best = (index, score, plan)
            }
            return best.map { (goals[$0.index], $0.plan) }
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
    @inlinable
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
    @inlinable
    public func planHierarchically<Primitive: GOAPAction>(
        from start: State,
        goal: State.Conditions,
        tasks: [GOAPTask<Primitive>],
        maxDepth: Int = 16,
        recovery: GOAPHierarchyRecovery = .none
    ) -> Result<GOAPHierarchicalPlan<Primitive>, GOAPHierarchyError>
    where Primitive.State == State {
        var none = GOAPSubPlanCache<Primitive>.off
        var stop = makeStop()
        return planLevel(
            from: start,
            goal: goal,
            // A goal that holds already is no search, and wants no list.
            fixed: start.satisfies(goal) ? nil : GOAPIndexedTask.numbering(tasks),
            tasksFor: { _ in tasks },
            owner: nil,
            depth: 0,
            maxDepth: maxDepth,
            recovery: recovery,
            cache: &none,
            stop: &stop
        )
    }

    /// Same as `planHierarchically(from:goal:tasks:maxDepth:recovery:)`, with
    /// sub-planners expanded from `cache` where it holds a sub-plan for an
    /// equivalent state, and what is searched added to it — see
    /// `GOAPSubPlanCache`. The top level itself is always searched.
    @inlinable
    public func planHierarchically<Primitive: GOAPAction>(
        from start: State,
        goal: State.Conditions,
        tasks: [GOAPTask<Primitive>],
        maxDepth: Int = 16,
        recovery: GOAPHierarchyRecovery = .none,
        cache: inout GOAPSubPlanCache<Primitive>
    ) -> Result<GOAPHierarchicalPlan<Primitive>, GOAPHierarchyError>
    where Primitive.State == State {
        var stop = makeStop()
        return planLevel(
            from: start,
            goal: goal,
            fixed: start.satisfies(goal) ? nil : GOAPIndexedTask.numbering(tasks),
            tasksFor: { _ in tasks },
            owner: nil,
            depth: 0,
            maxDepth: maxDepth,
            recovery: recovery,
            cache: &cache,
            stop: &stop
        )
    }

    /// Same as `planHierarchically(from:goal:tasks:maxDepth:recovery:)`, but
    /// the top level's tasks are generated per state by a closure — the
    /// hierarchical counterpart of `plan(from:goal:actionsFor:)`.
    ///
    /// The closure is invoked on every node expansion of the top-level search
    /// and must return the same tasks, in the same order, each time it is
    /// asked about the same state.
    @inlinable
    public func planHierarchically<Primitive: GOAPAction>(
        from start: State,
        goal: State.Conditions,
        tasksFor: (State) -> [GOAPTask<Primitive>],
        maxDepth: Int = 16,
        recovery: GOAPHierarchyRecovery = .none
    ) -> Result<GOAPHierarchicalPlan<Primitive>, GOAPHierarchyError>
    where Primitive.State == State {
        var none = GOAPSubPlanCache<Primitive>.off
        var stop = makeStop()
        return planLevel(
            from: start,
            goal: goal,
            fixed: nil,
            tasksFor: tasksFor,
            owner: nil,
            depth: 0,
            maxDepth: maxDepth,
            recovery: recovery,
            cache: &none,
            stop: &stop
        )
    }

    /// Same as `planHierarchically(from:goal:tasksFor:maxDepth:recovery:)`,
    /// with sub-planners expanded through `cache` — see `GOAPSubPlanCache`.
    @inlinable
    public func planHierarchically<Primitive: GOAPAction>(
        from start: State,
        goal: State.Conditions,
        tasksFor: (State) -> [GOAPTask<Primitive>],
        maxDepth: Int = 16,
        recovery: GOAPHierarchyRecovery = .none,
        cache: inout GOAPSubPlanCache<Primitive>
    ) -> Result<GOAPHierarchicalPlan<Primitive>, GOAPHierarchyError>
    where Primitive.State == State {
        var stop = makeStop()
        return planLevel(
            from: start,
            goal: goal,
            fixed: nil,
            tasksFor: tasksFor,
            owner: nil,
            depth: 0,
            maxDepth: maxDepth,
            recovery: recovery,
            cache: &cache,
            stop: &stop
        )
    }

    /// Expands `subPlanner` from `state` as a level at `depth`, through
    /// `cache` unless it is switched off.
    @inlinable
    func expand<Primitive: GOAPAction>(
        _ subPlanner: GOAPSubPlanner<Primitive>,
        from state: State,
        depth: Int,
        maxDepth: Int,
        recovery: GOAPHierarchyRecovery,
        cache: inout GOAPSubPlanCache<Primitive>,
        stop: inout GOAPSearchStop
    ) -> Result<GOAPHierarchicalPlan<Primitive>, GOAPHierarchyError>
    where Primitive.State == State {
        if depth > maxDepth {
            return .failure(.depthExceeded(subPlanner: subPlanner.name, depth: depth))
        }
        var key: GOAPSubPlanCache<Primitive>.Key?
        if cache.isOn {
            let wanted = cache.key(
                for: subPlanner.name,
                state: state,
                depth: depth,
                maxDepth: maxDepth,
                maxNodes: maxNodes,
                attempts: recovery.attempts
            )
            let goal = subPlanner.subGoal(from: state)
            if let hit = cache.lookup(wanted, depth: depth, from: state, reaching: goal) { return hit }
            key = wanted
        }
        let result = planLevel(
            from: state,
            goal: subPlanner.subGoal(from: state),
            fixed: subPlanner.fixedChildren,
            tasksFor: { subPlanner.subActions(in: $0) },
            owner: subPlanner.name,
            depth: depth,
            maxDepth: maxDepth,
            recovery: recovery,
            cache: &cache,
            stop: &stop
        )
        // A call that was stopped keeps nothing it worked out from then on:
        // "no plan" may only mean that there was no time to find one.
        if let key, stop.reason == nil { cache.store(key, result, depth: depth) }
        return result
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
    /// goal, or `.noPlan` when `goals` is empty — unless the call was
    /// stopped (see `timeBudget`), and then it is `.timeLimitReached` or
    /// `.cancelled`, for the answer of the goal that was being planned and
    /// of every goal after it is unknown. A plan found before the stop is
    /// still returned: under `.maxUtility` the best of those found, which
    /// need not be the best there is.
    @inlinable
    public func planHierarchically<Primitive: GOAPAction>(
        from start: State,
        goals: [GOAPGoal<State>],
        tasks: [GOAPTask<Primitive>],
        selectingBy strategy: GoalSelectionStrategy = .priority,
        maxDepth: Int = 16,
        recovery: GOAPHierarchyRecovery = .none
    ) -> Result<(goal: GOAPGoal<State>, plan: GOAPHierarchicalPlan<Primitive>), GOAPHierarchyError>
    where Primitive.State == State {
        var none = GOAPSubPlanCache<Primitive>.off
        return planHierarchically(
            from: start,
            goals: goals,
            tasks: tasks,
            selectingBy: strategy,
            maxDepth: maxDepth,
            recovery: recovery,
            cache: &none
        )
    }

    /// Same as `planHierarchically(from:goals:tasks:selectingBy:maxDepth:recovery:)`,
    /// with sub-planners expanded through `cache` — see `GOAPSubPlanCache`.
    /// The goals share it: a sub-plan found while planning for one goal
    /// serves the next.
    @inlinable
    public func planHierarchically<Primitive: GOAPAction>(
        from start: State,
        goals: [GOAPGoal<State>],
        tasks: [GOAPTask<Primitive>],
        selectingBy strategy: GoalSelectionStrategy = .priority,
        maxDepth: Int = 16,
        recovery: GOAPHierarchyRecovery = .none,
        cache: inout GOAPSubPlanCache<Primitive>
    ) -> Result<(goal: GOAPGoal<State>, plan: GOAPHierarchicalPlan<Primitive>), GOAPHierarchyError>
    where Primitive.State == State {
        var best: (goal: GOAPGoal<State>, plan: GOAPHierarchicalPlan<Primitive>)? = nil
        var bestScore: Int? = nil
        var firstFailure: GOAPHierarchyError? = nil
        // One call, one allowance of time, whatever the number of goals.
        var stop = makeStop()
        var stopFailure: GOAPHierarchyError? = nil
        // One list for every goal, made for the first that needs a search.
        var numbered: [GOAPIndexedTask<Primitive>]? = nil

        for goal in goals.sorted(by: { $0.priority > $1.priority }) {
            let holds = start.satisfies(goal.conditions)
            if !holds, numbered == nil { numbered = GOAPIndexedTask.numbering(tasks) }
            let result = planLevel(
                from: start,
                goal: goal.conditions,
                fixed: holds ? nil : numbered,
                tasksFor: { _ in tasks },
                owner: nil,
                depth: 0,
                maxDepth: maxDepth,
                recovery: recovery,
                cache: &cache,
                stop: &stop
            )
            if stop.reason != nil, case .failure(let error) = result {
                // Stopped: this goal's answer is unknown, and so is that of
                // every goal still to come — but for one that holds already
                // and needs no search to say so, which the loop goes on for.
                if stopFailure == nil { stopFailure = error }
                continue
            }
            switch result {
            case .success(let plan):
                switch strategy {
                case .priority:
                    return .success((goal, plan))
                case .maxUtility:
                    let score = goal.utility(afterPaying: plan.flattened.totalCost)
                    if bestScore.map({ score > $0 }) ?? true {
                        bestScore = score
                        best = (goal, plan)
                    }
                }
            case .failure(let error):
                if firstFailure == nil { firstFailure = error }
            }
        }

        // The best found before the stop is still a plan. With none, what
        // is known is that the looking was cut short.
        if let best { return .success(best) }
        return .failure(stopFailure ?? firstFailure ?? .noPlan)
    }

    /// The children of `subPlanner` planned as a level of their own from
    /// `state`, with everything below expanded: what `withExpandedCost`
    /// charges for.
    @inlinable
    func planChildren<Primitive: GOAPAction>(
        of subPlanner: GOAPSubPlanner<Primitive>,
        from state: State,
        maxDepth: Int
    ) -> Result<GOAPHierarchicalPlan<Primitive>, GOAPHierarchyError>
    where Primitive.State == State {
        var none = GOAPSubPlanCache<Primitive>.off
        var stop = makeStop()
        return planLevel(
            from: state,
            goal: subPlanner.subGoal(from: state),
            fixed: subPlanner.fixedChildren,
            tasksFor: { subPlanner.subActions(in: $0) },
            owner: nil,
            depth: 0,
            maxDepth: maxDepth,
            recovery: .none,
            cache: &none,
            stop: &stop
        )
    }

    /// Plans one level of a hierarchy and expands its sub-planners. `owner` is
    /// the sub-planner this level belongs to, or `nil` at the top.
    ///
    /// `fixed` is the level's tasks, each with its place, when they are the
    /// same in every state; `tasksFor` gives them state by state. A search
    /// over `fixed` only reads it. A search over what `tasksFor` returns
    /// has every state it expands make a list, and copy each task into it —
    /// a sub-planner with the closures it is made of, which are the same
    /// ones for every thread that plans with these tasks.
    @inlinable
    func planLevel<Primitive: GOAPAction>(
        from start: State,
        goal: State.Conditions,
        fixed: [GOAPIndexedTask<Primitive>]?,
        tasksFor: (State) -> [GOAPTask<Primitive>],
        owner: String?,
        depth: Int,
        maxDepth: Int,
        recovery: GOAPHierarchyRecovery,
        cache: inout GOAPSubPlanCache<Primitive>,
        stop: inout GOAPSearchStop
    ) -> Result<GOAPHierarchicalPlan<Primitive>, GOAPHierarchyError>
    where Primitive.State == State {
        // Sub-planners that failed to expand, by the state they failed in.
        // A recovery search leaves them out at exactly that state.
        var excluded: [State: Set<Int>] = [:]

        func searchLevel(
            from state: State
        ) -> Result<GOAPPlan<GOAPIndexedTask<Primitive>>, GOAPSearchFailure> {
            if let fixed {
                // Nothing left out anywhere: the list as it is.
                if excluded.isEmpty {
                    return runSearch(
                        from: state, goal: goal, fixed: fixed, actionsFor: { _ in [] },
                        trackingActions: false, stop: &stop
                    ).result
                }
                // Something is left out in some state: the list wherever it
                // is whole, and what is left of it where it is not.
                return runSearch(from: state, goal: goal, actionsFor: { node in
                    guard let skip = excluded[node] else { return fixed }
                    return fixed.filter { !skip.contains($0.index) }
                }, trackingActions: false, stop: &stop).result
            }
            return runSearch(from: state, goal: goal, actionsFor: { node in
                let skip = excluded[node]
                var offered: [GOAPIndexedTask<Primitive>] = []
                for (index, task) in tasksFor(node).enumerated() where skip?.contains(index) != true {
                    offered.append(GOAPIndexedTask(index: index, task: task))
                }
                return offered
            }, trackingActions: false, stop: &stop).result
        }
        // The failure of this level when a search of its own was stopped.
        func stopped(_ reason: GOAPSearchFailure) -> GOAPHierarchyError {
            reason == .cancelled
                ? .cancelled(subPlanner: owner, depth: depth)
                : .timeLimitReached(subPlanner: owner, depth: depth)
        }

        // `pending` is the plan currently being walked; `cursor` the next step
        // of it. `segmentStart` is where `pending` begins in `states`.
        var pending: [GOAPIndexedTask<Primitive>]
        switch searchLevel(from: start) {
        case .success(let levelPlan):
            pending = levelPlan.actions
        case .failure(.unreachable):
            if let owner {
                return .failure(.refinementFailed(subPlanner: owner, depth: depth))
            }
            return .failure(.noPlan)
        case .failure(.nodeLimitReached):
            return .failure(.nodeLimitReached(subPlanner: owner, depth: depth))
        case .failure(.timeLimitReached):
            return .failure(stopped(.timeLimitReached))
        case .failure(.cancelled):
            return .failure(stopped(.cancelled))
        }

        var steps: [GOAPHierarchicalPlan<Primitive>.Step] = []
        var states: [State] = []
        // Room for the plan as it was found: each array is then made once,
        // and grows only if the level has to be planned again.
        steps.reserveCapacity(pending.count)
        states.reserveCapacity(pending.count + 1)
        states.append(start)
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
                    let expansion = expand(
                        subPlanner,
                        from: actual,
                        depth: depth + 1,
                        maxDepth: maxDepth,
                        recovery: recovery,
                        cache: &cache,
                        stop: &stop
                    )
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
            // from the state actually reached, or give up. A call that has
            // been stopped plans nothing again: the failure is that it was
            // stopped, which an expansion below has already said.
            guard attemptsLeft > 0, stop.reason == nil else { return .failure(failure) }
            attemptsLeft -= 1
            if let failedTask {
                excluded[actual, default: []].insert(failedTask)
            }
            guard case .success(let rest) = searchLevel(from: actual) else {
                // No other route — unless the looking was cut short, and
                // then whether there is one is not known.
                if let reason = stop.reason { return .failure(stopped(reason)) }
                return .failure(failure)
            }
            pending = rest.actions
            cursor = 0
            segmentStart = states.count - 1
        }

        return .success(GOAPHierarchicalPlan(steps: steps, states: states))
    }

    /// What is wrong with `cost` as the cost of `action` in some state, or
    /// `nil` when it is acceptable: not negative, and not below the action's
    /// declared `minimumCost`.
    @usableFromInline
    static func costViolation<Action: GOAPAction>(
        of action: Action,
        cost: Int
    ) -> String? where Action.State == State {
        if cost < 0 {
            return "action '\(action.name)' has negative cost \(cost)"
        }
        let minimum = action.minimumCost
        if cost < minimum {
            return "action '\(action.name)' costs \(cost), below its minimumCost of \(minimum)"
        }
        return nil
    }

    /// The report of a search that was not made, because `reachability`
    /// shows that `goal` cannot come to hold.
    @inlinable
    static func ruledOut<Action: GOAPAction>(
        _ goal: State.Conditions,
        from start: State,
        by reachability: State.Reachability,
        actions: [Action]
    ) -> GOAPSearchReport<Action> where Action.State == State {
        // The actions that cannot apply anywhere, by name: a name is listed
        // once, and not at all if any action of that name could apply.
        var names: [String] = []
        var mayApply: Set<String> = []
        for action in actions where State.mayHold(action.preconditions, in: reachability) {
            mayApply.insert(action.name)
        }
        var listed: Set<String> = []
        for action in actions {
            let name = action.name
            if listed.insert(name).inserted && !mayApply.contains(name) { names.append(name) }
        }
        return GOAPSearchReport(
            result: .failure(.unreachable),
            statistics: GOAPSearchStatistics(
                expandedNodes: 0, generatedNodes: 0, reachedStates: 1,
                reopenedNodes: 0, peakFrontier: 0
            ),
            closest: GOAPPlan(actions: [], states: [start]),
            remainingDistance: start.heuristicDistance(to: goal),
            inapplicableActions: names
        )
    }

    /// The plan that leads from the start of a search to the state numbered
    /// `target`: the actions along the cheapest path found, and every state
    /// on the way. `fixed` and `lists` are the search's: where a node's
    /// action is looked up.
    @inlinable
    static func path<Action: GOAPAction>(
        to target: Int,
        nodes: UnsafeMutablePointer<GOAPSearchNode<State>>,
        fixed: [Action]?,
        lists: [[Action]]
    ) -> GOAPPlan<Action> where Action.State == State {
        var length = 0
        var node = target
        while node != 0 {
            length += 1
            node = Int(nodes[node].parent)
        }

        // Collected from the goal back to the start, then turned round.
        var actions: [Action] = []
        var states: [State] = []
        actions.reserveCapacity(length)
        states.reserveCapacity(length + 1)
        states.append(nodes[target].state)
        node = target
        while node != 0 {
            let place = Int(nodes[node].action)
            actions.append(fixed?[place] ?? lists[Int(nodes[node].list)][place])
            node = Int(nodes[node].parent)
            states.append(nodes[node].state)
        }
        actions.reverse()
        states.reverse()
        return GOAPPlan(actions: actions, states: states)
    }
}

/// A task tagged with its position in the list its level offered for a state,
/// so one particular sub-planner can be left out of a recovery search.
@usableFromInline
struct GOAPIndexedTask<Primitive: GOAPAction>: GOAPAction {
    @usableFromInline typealias State = Primitive.State

    @usableFromInline let index: Int
    @usableFromInline let task: GOAPTask<Primitive>

    @inlinable
    init(index: Int, task: GOAPTask<Primitive>) {
        self.index = index
        self.task = task
    }

    /// `tasks`, each with its place among them.
    @inlinable
    static func numbering(_ tasks: [GOAPTask<Primitive>]) -> [GOAPIndexedTask<Primitive>] {
        var numbered: [GOAPIndexedTask<Primitive>] = []
        numbered.reserveCapacity(tasks.count)
        for index in tasks.indices { numbered.append(GOAPIndexedTask(index: index, task: tasks[index])) }
        return numbered
    }

    @inlinable var name: String { task.name }
    @inlinable var cost: Int { task.cost }
    @inlinable var preconditions: State.Conditions { task.preconditions }
    @inlinable var effects: State.Effects { task.effects }
    @inlinable var minimumCost: Int { task.minimumCost }

    @inlinable func cost(in state: State) -> Int { task.cost(in: state) }
}
