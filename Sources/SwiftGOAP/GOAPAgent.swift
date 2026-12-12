/// Runs plans: decides, update by update, which action an agent should be
/// performing, and keeps that decision in step with the world.
///
/// The agent is a value that never calls into your code. Each frame you hand
/// it the world as you observe it and it tells you what to stop, what to
/// begin and what to carry on with:
///
/// ```swift
/// let update = agent.update(observing: world.state)
/// if let ended = update.ended     { stop(ended.action, ended.reason) }
/// if let started = update.started { begin(started) }
/// if let current = update.current { perform(current) }
/// ```
///
/// **The world is yours.** The agent keeps no model of the world: it
/// remembers the states you showed it only to tell whether anything changed.
/// An action's effects are predictions the planner used; what counts is the
/// state you observe. An action is over when the world no longer needs it:
/// each update the agent asks its plan where it stands
/// (`GOAPPlan.resumeIndex`), so it moves on when an action's work shows up,
/// skips ahead when the world gets there by itself, falls back when progress
/// is undone, and plans again only when nothing left of the plan fits.
///
/// **Failure is yours to report.** When an action cannot be carried out and
/// the world looks no different for it, call `reportFailure(of:)`. The agent
/// then leaves that action out of its plans for a while, so it does not plan
/// straight back into it. Better still, record the failure as a fact in your
/// state ("door is locked"), which lets the planner reason about it.
///
/// **Goals are conditions to keep true.** A satisfied goal is never pursued.
/// The agent works on the best unsatisfied goal it can plan for, and looks
/// again when the world changes: a goal that stops holding, or one that
/// becomes reachable, can take over from the one in progress.
///
/// **Time is yours too.** There is no clock; `update` adds the `elapsed` you
/// pass (1 by default, so "per update") to the agent's `time`. Inertia, bans
/// and retries are all measured in those units.
///
/// Actions and goals are told apart by `name`: give every action and every
/// goal a distinct one, and let generated actions carry their parameter in
/// it ("goTo(armory)").
///
/// Composite actions are not expanded: an agent over `GOAPTask` hands a
/// `.subPlanner` step to you like any other action.
public struct GOAPAgent<Action: GOAPAction>: Sendable {
    /// The world state the agent's actions and goals are written against.
    public typealias State = Action.State

    // MARK: Configuration

    /// The planner every search runs on. Changing it makes the agent try
    /// again goals it had given up on; assigning the value it already has
    /// changes nothing.
    public var planner: GOAPPlanner<State> {
        didSet {
            guard planner.maxNodes != oldValue.maxNodes
                || planner.trapsOnCostBelowMinimum != oldValue.trapsOnCostBelowMinimum else { return }
            configVersion += 1
            configChanged = true
        }
    }

    /// Pacing of bans, retries and goal switches.
    public var policy: GOAPAgentPolicy

    /// How long an action, once begun, is kept whatever the observed state
    /// says — in the units of `elapsed`. During that time the plan is not
    /// re-read: the action does not complete, is not invalidated and is not
    /// preempted. Only `reportFailure(of:)` and `reset()` end it early. Use it
    /// to keep the agent from twitching when facts flicker. Defaults to 0.
    public var inertia: @Sendable (Action) -> Int

    /// The goals, as last set. A goal is identified by its `name`.
    public private(set) var goals: [GOAPGoal<State>]

    /// How the agent chooses between goals.
    public private(set) var strategy: GoalSelectionStrategy

    // MARK: Observable state

    /// The sum of every `elapsed` passed to `update`.
    public private(set) var time = 0

    /// Whether the agent is running a plan, has nothing to do, or can do
    /// nothing. `.idle` until the first `update`.
    public private(set) var status: GOAPAgentStatus = .idle

    /// The goal being pursued, or `nil` when idle or stuck.
    public private(set) var currentGoal: GOAPGoal<State>?

    /// The action the caller should be performing, or `nil`.
    public private(set) var currentAction: Action?

    /// The state passed to the most recent `update`.
    public private(set) var lastObservation: State?

    /// Searches, bans and goals without a plan — see `GOAPAgentDiagnostics`.
    public private(set) var diagnostics = GOAPAgentDiagnostics<Action>()

    /// The plan being followed, as the planner returned it.
    public var plan: GOAPPlan<Action>? { follower?.plan }

    /// Index of `currentAction` in `plan`.
    public var stepIndex: Int? { follower?.cursor }

    // MARK: Private state

    private var actionsFor: @Sendable (State) -> [Action]
    private var follower: PlanFollower<Action>?
    private var runningSince = 0
    private var heldLastUpdate = false

    private var pendingFailure = false
    private var pendingReset = false
    private var pendingReconsider = false
    private var pendingReplan = false
    private var goalsTouched = false
    private var configChanged = false
    private var configVersion = 0
    private var banVersion = 0

    private var satisfiedGoals: Set<String> = []
    private var attempts: [Attempt] = []
    private var bans: [GOAPActionBan] = []
    private var failureCounts: [String: Int] = [:]
    /// The earliest time at which a search that was put off because of
    /// `policy.retryInterval` may run. The update that reaches it looks at
    /// the goals again even if nothing else has changed.
    private var retryAt: Int?

    /// The last search for a goal, and what that search depended on. While
    /// the state, the configuration and the bans are what they were, it
    /// answers for the goal without another search.
    private struct Attempt: Sendable {
        let goal: String
        let state: State
        let configVersion: Int
        let banVersion: Int
        let time: Int
        /// The plan that was found. `nil` when the search failed.
        let plan: GOAPPlan<Action>?
        /// The failed search. `nil` when a plan was found.
        let failure: GOAPSearchReport<Action>?
    }

    // MARK: Creating an agent

    /// Creates an agent that plans over a fixed set of actions.
    public init(
        goals: [GOAPGoal<State>],
        actions: [Action],
        strategy: GoalSelectionStrategy = .priority,
        planner: GOAPPlanner<State> = GOAPPlanner(),
        policy: GOAPAgentPolicy = GOAPAgentPolicy(),
        inertia: @escaping @Sendable (Action) -> Int = { _ in 0 }
    ) {
        self.init(
            goals: goals,
            actionsFor: { _ in actions },
            strategy: strategy,
            planner: planner,
            policy: policy,
            inertia: inertia
        )
    }

    /// Creates an agent whose actions are generated per state — the
    /// counterpart of `GOAPPlanner.plan(from:goal:actionsFor:)`. The closure
    /// is asked for every state a search visits and has to answer the same
    /// way each time for the same state.
    public init(
        goals: [GOAPGoal<State>],
        actionsFor: @escaping @Sendable (State) -> [Action],
        strategy: GoalSelectionStrategy = .priority,
        planner: GOAPPlanner<State> = GOAPPlanner(),
        policy: GOAPAgentPolicy = GOAPAgentPolicy(),
        inertia: @escaping @Sendable (Action) -> Int = { _ in 0 }
    ) {
        self.goals = goals
        self.actionsFor = actionsFor
        self.strategy = strategy
        self.planner = planner
        self.policy = policy
        self.inertia = inertia
    }

    // MARK: Changing the configuration

    /// Replaces the goals. Nothing happens until the next `update`, and then
    /// only as much as the change calls for: a plan whose goal is still there
    /// (by name) carries on, checked against that goal's conditions as they
    /// are now. So it is fine to call this every frame with freshly computed
    /// priorities: plans already found are scored again with the new
    /// priorities, without a search.
    ///
    /// Where `State.Conditions` is `Equatable` — it is for both built-in
    /// states — a call that changes nothing costs nothing, and a goal whose
    /// conditions changed under the same name is planned for afresh. For
    /// other states the agent cannot tell whether conditions changed: the
    /// next update re-reads which goals hold and whether the running plan
    /// still reaches its goal, which takes no search, but a goal it had found
    /// no plan for is not searched again just because it was passed in again.
    /// Call `reconsider()` as well if you changed what such a goal asks for.
    public mutating func setGoals(_ newGoals: [GOAPGoal<State>]) {
        replaceGoals(newGoals, rewritten: [])
    }

    /// Installs `newGoals`. `rewritten` names the goals known to ask for
    /// something else than they did under the same name.
    fileprivate mutating func replaceGoals(_ newGoals: [GOAPGoal<State>], rewritten: Set<String>) {
        let before = goals.map { Signature(name: $0.name, priority: $0.priority) }
        let after = newGoals.map { Signature(name: $0.name, priority: $0.priority) }
        goals = newGoals
        goalsTouched = true

        // What was found out about a goal that now asks for something else
        // no longer answers for it.
        if !rewritten.isEmpty { attempts.removeAll { rewritten.contains($0.goal) } }
        guard before != after else { return }

        configChanged = true
        let names = Set(after.map(\.name))
        attempts.removeAll { !names.contains($0.goal) }
        satisfiedGoals.formIntersection(names)
    }

    /// Replaces the actions. The next `update` plans again; if the new plan
    /// begins with the action already running, that action simply carries on.
    /// While inertia holds the running action, the new plan waits for it.
    public mutating func setActions(_ actions: [Action]) {
        setActions(generatedBy: { _ in actions })
    }

    /// Replaces the actions with ones generated per state.
    public mutating func setActions(generatedBy actionsFor: @escaping @Sendable (State) -> [Action]) {
        self.actionsFor = actionsFor
        configVersion += 1
        configChanged = true
        pendingReplan = true
    }

    /// Changes how the agent chooses between goals.
    public mutating func setStrategy(_ newStrategy: GoalSelectionStrategy) {
        guard newStrategy != strategy else { return }
        strategy = newStrategy
        configChanged = true
    }

    // MARK: Talking to the agent between updates

    /// Tells the agent that `action` could not be carried out. The next
    /// `update` ends it with `.failed` — inertia does not protect it — leaves
    /// it out of the agent's plans for `policy.failureCooldown`, and plans
    /// again.
    ///
    /// A report that does not name the action currently running is ignored
    /// and counted in `diagnostics.staleFailureReports`: it is about an
    /// action the agent has already moved on from.
    public mutating func reportFailure(of action: Action) {
        guard let current = currentAction, current.name == action.name else {
            diagnostics.staleFailureReports += 1
            return
        }
        pendingFailure = true
    }

    /// Asks the agent to look at every goal afresh on the next `update`,
    /// including goals it had found no plan for. While a plan is running that
    /// means the goals that could take over from it; the plan itself carries
    /// on if none does.
    public mutating func reconsider() {
        pendingReconsider = true
        attempts.removeAll()
    }

    /// Makes the agent start over. The next `update` ends the current action
    /// with `.cancelled` — inertia does not protect it — and chooses a goal
    /// from scratch, with every ban and every remembered failure forgotten.
    public mutating func reset() {
        pendingReset = true
    }

    // MARK: Updating

    /// Brings the agent up to date with the world and returns what to do.
    ///
    /// - Parameters:
    ///   - state: The world as observed now. It has to hold every fact the
    ///     actions' effects touch, exactly as a state you plan from does.
    ///   - elapsed: Time since the previous update, in units of your choice;
    ///     must not be negative.
    ///
    /// When the observed state and the configuration are what they were, an
    /// update costs one state comparison and nothing is searched, whether
    /// the agent is running, idle or stuck. `elapsed` adds up to at most
    /// `Int.max`, where `time` stays.
    @discardableResult
    public mutating func update(observing state: State, elapsed: Int = 1) -> GOAPAgentUpdate<Action> {
        precondition(elapsed >= 0, "GOAPAgent.update: elapsed must not be negative")
        time = time.addingUpTo(elapsed)
        let bansLifted = liftExpiredBans()
        let goalBefore = currentGoal?.name

        let isFirst = lastObservation == nil
        let changed = isFirst || lastObservation != state
        lastObservation = state

        let running = currentAction
        let searchesBefore = diagnostics.searchCount
        // Why the running action stops, if it does, and whether it may carry
        // on unannounced when the next plan begins with it.
        var endReason: GOAPActionEndReason?
        var mayContinue = false
        // Why a goal has to be chosen, if one does.
        var need: GOAPSearchTrigger?

        // 1. Interruptions the caller asked for. Inertia does not hold these.
        if pendingReset {
            if running != nil { endReason = .cancelled }
            follower = nil
            currentGoal = nil
            attempts.removeAll()
            bans.removeAll()
            failureCounts.removeAll()
            satisfiedGoals.removeAll()
            retryAt = nil
            banVersion += 1
            need = .requested
        } else if pendingFailure, let running {
            ban(running.name)
            endReason = .failed
            follower = nil
            need = .actionFailed
        }
        pendingReset = false
        pendingFailure = false

        // 2. Inertia: inside the window nothing is re-read.
        if let running, endReason == nil, time - runningSince < inertia(running) {
            heldLastUpdate = true
            refreshDiagnostics()
            return GOAPAgentUpdate(
                ended: nil, started: nil, current: running, goal: currentGoal,
                status: status, search: nil, isHeldByInertia: true, goalChanged: false
            )
        }
        let wasHeld = heldLastUpdate
        heldLastUpdate = false
        // A search put off by `retryInterval` has come due.
        let retryDue = retryAt.map { time >= $0 } ?? false
        if retryDue { retryAt = nil }
        // Whether anything the decisions below depend on may have moved.
        let evaluate = changed || configChanged || goalsTouched || wasHeld
            || bansLifted || pendingReconsider || retryDue

        // 3. Which goals hold, and which have just stopped holding.
        var becameUnsatisfied = false
        if evaluate || need != nil {
            var holding: Set<String> = []
            for goal in goals where goal.isSatisfied(by: state) { holding.insert(goal.name) }
            becameUnsatisfied = goals.contains {
                satisfiedGoals.contains($0.name) && !holding.contains($0.name)
            }
            satisfiedGoals = holding
            attempts.removeAll { holding.contains($0.goal) }
        }

        // 4. Follow the plan.
        if var following = follower {
            let goal = goals.first(where: { $0.name == currentGoal?.name })
            if goal == nil, evaluate || pendingReplan {
                // The goal this plan served is no longer among the goals.
                endReason = .cancelled
                mayContinue = true
                follower = nil
                currentGoal = nil
                need = .configurationChanged
            } else if pendingReplan {
                endReason = .invalidated
                mayContinue = true
                follower = nil
                need = .configurationChanged
            } else if evaluate, let goal {
                currentGoal = goal
                following.goal = goal.conditions
                switch following.plan.resumeIndex(from: state, goal: following.goal) {
                case nil:
                    endReason = .invalidated
                    mayContinue = true
                    follower = nil
                    need = .planInvalidated
                case following.plan.count:
                    endReason = .completed
                    follower = nil
                    currentGoal = nil
                    need = .goalReached
                case let index?:
                    if index > following.cursor {
                        endReason = .completed
                    } else if index < following.cursor {
                        endReason = .invalidated
                    }
                    following.cursor = index
                    follower = following
                }
            }
        }
        pendingReplan = false
        if endReason == .completed, let running { failureCounts[running.name] = nil }

        // 5. While a plan is running, see whether another goal should take over.
        var reconsidered = false
        if let following = follower, let current = currentGoal, evaluate {
            if let (goal, plan) = challenger(to: current, following: following, in: state) {
                if endReason != .completed {
                    endReason = .preempted
                    mayContinue = true
                }
                adopt(plan, for: goal, in: state)
            }
            reconsidered = diagnostics.searchCount != searchesBefore
        }

        // 6. With no plan, choose a goal — unless nothing a choice depends on
        // has moved since the last one came up empty.
        if follower == nil, evaluate || need != nil {
            select(in: state)
        }
        if follower != nil { status = .running }

        // 7. Work out what the caller has to stop and begin.
        let next = follower?.current
        var ended: GOAPActionEnd<Action>?
        var started: Action?
        if let running {
            if let reason = endReason {
                if mayContinue, let next, next.name == running.name {
                    // The new plan begins with the action already running.
                } else {
                    ended = GOAPActionEnd(action: running, reason: reason)
                    if let next {
                        started = next
                        runningSince = time
                    }
                }
            }
        } else if let next {
            started = next
            runningSince = time
        }
        currentAction = next

        var trigger: GOAPSearchTrigger?
        if diagnostics.searchCount != searchesBefore {
            if let need {
                trigger = need
            } else if isFirst {
                trigger = .firstUpdate
            } else if becameUnsatisfied {
                trigger = .goalBecameUnsatisfied
            } else if pendingReconsider {
                trigger = .requested
            } else if configChanged {
                trigger = .configurationChanged
            } else if bansLifted && !changed {
                trigger = .banLifted
            } else {
                trigger = reconsidered && (changed || wasHeld) ? .reconsidered : .retry
            }
        }
        if evaluate || need != nil { refreshDiagnostics() }
        pendingReconsider = false
        configChanged = false
        goalsTouched = false

        return GOAPAgentUpdate(
            ended: ended, started: started, current: next, goal: currentGoal,
            status: status, search: trigger, isHeldByInertia: false,
            goalChanged: currentGoal?.name != goalBefore
        )
    }

    // MARK: Choosing a goal

    /// Unsatisfied goals in the order they are tried: higher priority first,
    /// and among equals the one listed first.
    private func candidates() -> [GOAPGoal<State>] {
        goals.enumerated()
            .filter { !satisfiedGoals.contains($0.element.name) }
            .sorted {
                $0.element.priority != $1.element.priority
                    ? $0.element.priority > $1.element.priority
                    : $0.offset < $1.offset
            }
            .map(\.element)
    }

    /// Chooses a goal when there is no plan. Leaves the agent running, idle
    /// (every goal holds) or stuck (no unsatisfied goal has a plan).
    private mutating func select(in state: State) {
        let order = candidates()
        currentGoal = nil

        switch strategy {
        case .priority:
            for goal in order {
                if let plan = plan(for: goal, in: state, choosingAfresh: true) {
                    adopt(plan, for: goal, in: state)
                    return
                }
            }

        case .maxUtility:
            // The first plan found leads whatever it scores: a goal of last
            // resort with priority `Int.min` scores no higher than `Int.min`.
            var best: (goal: GOAPGoal<State>, plan: GOAPPlan<Action>, score: Int)?
            for goal in order {
                guard let plan = plan(for: goal, in: state, choosingAfresh: true) else { continue }
                let score = goal.utility(afterPaying: plan.totalCost)
                if best.map({ score > $0.score }) ?? true {
                    best = (goal, plan, score)
                }
            }
            if let best {
                adopt(best.plan, for: best.goal, in: state)
                return
            }
        }
        status = candidates().isEmpty ? .idle : .stuck
    }

    /// A goal that should take over from `current`, with its plan, or `nil`.
    private mutating func challenger(
        to current: GOAPGoal<State>,
        following: PlanFollower<Action>,
        in state: State
    ) -> (goal: GOAPGoal<State>, plan: GOAPPlan<Action>)? {
        let order = candidates().filter { $0.name != current.name }

        switch strategy {
        case .priority:
            // Only a goal that matters strictly more can interrupt.
            for goal in order where goal.priority > current.priority {
                if let plan = plan(for: goal, in: state, choosingAfresh: false) { return (goal, plan) }
            }
            return nil

        case .maxUtility:
            // The running goal is worth its priority less what is left to pay.
            let remaining = following.plan
                .replayed(from: state, startingAt: following.cursor)?.totalCost ?? 0
            var best: (goal: GOAPGoal<State>, plan: GOAPPlan<Action>)?
            // What a challenger has to beat. Like the scores it is compared
            // with, it stays inside `Int` whatever the priority and margin.
            var bestScore = current.utility(afterPaying: remaining)
                .addingUpTo(Swift.max(0, policy.utilitySwitchMargin))
            for goal in order {
                guard let plan = plan(for: goal, in: state, choosingAfresh: false) else { continue }
                let score = goal.utility(afterPaying: plan.totalCost)
                if score > bestScore {
                    bestScore = score
                    best = (goal, plan)
                }
            }
            return best
        }
    }

    private mutating func adopt(_ plan: GOAPPlan<Action>, for goal: GOAPGoal<State>, in state: State) {
        // A plan made from `state` normally resumes at 0; this skips leading
        // steps the world turns out not to need. The plan is never empty:
        // `plan(for:in:choosingAfresh:)` hands out none for a goal that holds.
        let start = plan.resumeIndex(from: state, goal: goal.conditions) ?? 0
        follower = PlanFollower(
            plan: plan,
            goal: goal.conditions,
            cursor: Swift.min(start, Swift.max(0, plan.count - 1))
        )
        currentGoal = goal
        status = .running
    }

    // MARK: Searching, and remembering searches

    /// A plan for `goal` from `state`, or `nil` when there is none or it is
    /// too soon to look.
    ///
    /// While the state, the actions, the planner and the bans are what they
    /// were at the last search for this goal, that search still answers: its
    /// plan is handed out again, or its failure stands, and nothing is
    /// searched. New actions, a new planner or a change of bans can change
    /// the answer outright and are worth a search at once. A state that
    /// merely moved, perhaps for reasons that have nothing to do with this
    /// goal, is worth one no more often than `policy.retryInterval` — except
    /// that a goal which had a plan is looked at straight away when a goal is
    /// being chosen from scratch (`choosingAfresh`).
    private mutating func plan(
        for goal: GOAPGoal<State>,
        in state: State,
        choosingAfresh: Bool
    ) -> GOAPPlan<Action>? {
        if let attempt = attempts.first(where: { $0.goal == goal.name }),
           attempt.configVersion == configVersion, attempt.banVersion == banVersion {
            if attempt.state == state {
                guard let plan = attempt.plan else { return nil }
                // Hand the plan out again only if it still answers for the
                // goal: the goal may have been given other conditions in a
                // way the agent had no means of noticing.
                if plan.resumeIndex(from: state, goal: goal.conditions) != nil { return plan }
            } else if !(choosingAfresh && attempt.plan != nil) {
                let due = attempt.time.addingUpTo(Swift.max(0, policy.retryInterval))
                if time < due {
                    // Not yet; come back to it when the time is up, whether
                    // or not the world moves again before then.
                    retryAt = Swift.min(retryAt ?? due, due)
                    return nil
                }
            }
        }

        let report = search(for: goal, from: state)
        attempts.removeAll { $0.goal == goal.name }
        if let plan = report.plan, plan.isEmpty {
            // The goal holds already: there is nothing to pursue.
            satisfiedGoals.insert(goal.name)
            return nil
        }
        attempts.append(Attempt(
            goal: goal.name, state: state, configVersion: configVersion, banVersion: banVersion,
            time: time, plan: report.plan, failure: report.plan == nil ? report : nil
        ))
        return report.plan
    }

    private mutating func search(
        for goal: GOAPGoal<State>,
        from state: State
    ) -> GOAPSearchReport<Action> {
        let banned = Set(bans.map(\.name))
        let report: GOAPSearchReport<Action>
        if banned.isEmpty {
            report = planner.search(from: state, goal: goal.conditions, actionsFor: actionsFor)
        } else {
            let source = actionsFor
            report = planner.search(from: state, goal: goal.conditions, actionsFor: { visited in
                source(visited).filter { !banned.contains($0.name) }
            })
        }
        diagnostics.searchCount += 1
        diagnostics.lastSearch = report
        return report
    }

    // MARK: Bans

    private mutating func ban(_ name: String) {
        let failures = (failureCounts[name] ?? 0) + 1
        failureCounts[name] = failures

        let ceiling = Swift.max(0, policy.maxFailureCooldown)
        var cooldown = Swift.min(Swift.max(0, policy.failureCooldown), ceiling)
        var doublings = failures - 1
        while doublings > 0 && cooldown < ceiling {
            cooldown = cooldown > ceiling / 2 ? ceiling : cooldown * 2
            doublings -= 1
        }
        guard cooldown > 0 else { return }

        bans.removeAll { $0.name == name }
        bans.append(GOAPActionBan(
            name: name, until: time.addingUpTo(cooldown), consecutiveFailures: failures
        ))
        banVersion += 1
    }

    /// Drops bans whose time is up. Returns whether any was dropped.
    private mutating func liftExpiredBans() -> Bool {
        guard bans.contains(where: { $0.until <= time }) else { return false }
        bans.removeAll { $0.until <= time }
        banVersion += 1
        return true
    }

    private mutating func refreshDiagnostics() {
        diagnostics.bannedActions = bans
        var failures: [GOAPGoalFailure<Action>] = []
        for goal in candidates() {
            guard let attempt = attempts.first(where: { $0.goal == goal.name }),
                  let report = attempt.failure else { continue }
            failures.append(GOAPGoalFailure(goal: goal.name, report: report, time: attempt.time))
        }
        diagnostics.unplannableGoals = failures
    }

    private struct Signature: Equatable {
        let name: String
        let priority: Int
    }
}

extension GOAPAgent: CustomStringConvertible {
    /// A one-line account of what the agent is doing, meant for logs.
    public var description: String {
        var text: String
        switch status {
        case .running:
            let goal = currentGoal?.name ?? "?"
            let action = currentAction?.name ?? "?"
            let step = (stepIndex ?? 0) + 1
            text = "running '\(goal)': step \(step) of \(plan?.count ?? 0), \(action)"
        case .idle:
            text = "idle: every goal holds"
        case .stuck:
            let names = diagnostics.unplannableGoals.map(\.goal).joined(separator: ", ")
            text = "stuck: no plan for \(names)"
        }
        if !diagnostics.bannedActions.isEmpty {
            text += "; banned: " + diagnostics.bannedActions.map(\.name).joined(separator: ", ")
        }
        return text
    }
}

extension GOAPAgent where Action.State.Conditions: Equatable {
    /// Replaces the goals, noticing what changed. A call with the goals the
    /// agent already has does nothing at all; a goal whose conditions differ
    /// from those it had under the same name is planned for afresh on the
    /// next `update`. See the general `setGoals(_:)` for the rest.
    public mutating func setGoals(_ newGoals: [GOAPGoal<State>]) {
        let unchanged = goals.count == newGoals.count && zip(goals, newGoals).allSatisfy {
            $0.name == $1.name && $0.priority == $1.priority && $0.conditions == $1.conditions
        }
        guard !unchanged else { return }

        var known: [String: State.Conditions] = [:]
        for goal in goals where known[goal.name] == nil { known[goal.name] = goal.conditions }
        var rewritten: Set<String> = []
        for goal in newGoals {
            if let conditions = known[goal.name], conditions != goal.conditions {
                rewritten.insert(goal.name)
            }
        }
        replaceGoals(newGoals, rewritten: rewritten)
    }
}

private extension Int {
    /// `self + amount` for an `amount` that is not negative, held at
    /// `Int.max` where the sum would pass it.
    func addingUpTo(_ amount: Int) -> Int {
        let (sum, overflowed) = addingReportingOverflow(amount)
        return overflowed ? .max : sum
    }
}

/// One plan being followed towards one goal: the single-level core of the
/// agent, kept apart so that a hierarchy can stack several of them.
struct PlanFollower<Action: GOAPAction>: Sendable {
    var plan: GOAPPlan<Action>
    var goal: Action.State.Conditions
    var cursor: Int

    var current: Action { plan.actions[cursor] }
}
