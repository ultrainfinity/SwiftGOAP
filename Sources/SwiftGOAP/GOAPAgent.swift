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
    ///
    /// "Changing" is what could change an answer the agent remembers:
    /// another `maxNodes`, or more time than before. A planner given less
    /// time, as one might do from frame to frame, leaves what the agent
    /// knows standing: a search that failed with more would fail with less.
    /// `shouldStop` and `stopsWhenTaskIsCancelled` change nothing either,
    /// for a search they stopped is not remembered in the first place.
    public var planner: GOAPPlanner<State> {
        didSet {
            guard planner.maxNodes != oldValue.maxNodes
                || planner.trapsOnCostBelowMinimum != oldValue.trapsOnCostBelowMinimum
                || (planner.timeBudgetTicks ?? .max) > (oldValue.timeBudgetTicks ?? .max) else { return }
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
    @inlinable public var time: Int { _time }

    /// Whether the agent is running a plan, has nothing to do, or can do
    /// nothing. `.idle` until the first `update`.
    @inlinable public var status: GOAPAgentStatus { _status }

    /// The goal being pursued, or `nil` when idle or stuck.
    @inlinable public var currentGoal: GOAPGoal<State>? { _currentGoal }

    /// The action the caller should be performing, or `nil`.
    @inlinable public var currentAction: Action? { _currentAction }

    /// The state passed to the most recent `update`.
    @inlinable public var lastObservation: State? { _lastObservation }

    /// Searches, bans and goals without a plan — see `GOAPAgentDiagnostics`.
    @inlinable public var diagnostics: GOAPAgentDiagnostics<Action> { _diagnostics }

    /// The plan being followed, as the planner returned it.
    @inlinable public var plan: GOAPPlan<Action>? { follower?.plan }

    /// Index of `currentAction` in `plan`.
    @inlinable public var stepIndex: Int? { follower?.cursor }

    /// Whether the latest update wanted a search and got no answer: it was
    /// told to leave searching for later (`searching: false`), the planner
    /// was stopped, or the update's time was up before the search had its
    /// turn. The goals are listed last in `diagnostics.unplannableGoals`,
    /// and the next update that may search takes them up first.
    ///
    /// This is what to ask after `update(observing:elapsed:searching:)`
    /// with `searching: false`: `true` means the agent has decided all it
    /// can without a search and the rest is for somebody with the time —
    /// a copy of the agent updated on another thread, say.
    @inlinable public var hasUnansweredSearches: Bool { !unanswered.isEmpty }

    // MARK: Private state

    // Everything from here to the initialisers is internal. It is marked as
    // usable from inlined code because `update` is inlined into the caller's
    // build, where it can be compiled for the caller's own state and action
    // types; none of it is part of the API.

    // What the read-only properties above hand out.
    @usableFromInline var _time = 0
    @usableFromInline var _status: GOAPAgentStatus = .idle
    @usableFromInline var _currentGoal: GOAPGoal<State>?
    @usableFromInline var _currentAction: Action?
    @usableFromInline var _lastObservation: State?
    @usableFromInline var _diagnostics = GOAPAgentDiagnostics<Action>()

    @usableFromInline var actionsFor: @Sendable (State) -> [Action]
    /// The actions, when they are a fixed list and not generated per state.
    /// A search is given the list itself: the planner can go through a list
    /// beforehand, and keeps track of its actions without reading a name.
    @usableFromInline var fixedActions: [Action]?
    /// What can cut the searches of the update in hand short — the planner's
    /// time budget and its other reasons to stop — is one thing for the
    /// whole update, made at its first search: an update is one call, with
    /// one allowance of time, however many goals it searches for. Between
    /// the searches the agent keeps what changes of it, and no more: an
    /// agent is copied about, and these are three plain words.
    @usableFromInline var stopIsMade = false
    @usableFromInline var stopDeadline: UInt64 = .max
    @usableFromInline var stopCountdown = Int.max
    @usableFromInline var stopReason: GOAPSearchFailure?
    /// Whether the update in hand leaves its searches for later: see
    /// `update(observing:elapsed:searching:)`.
    @usableFromInline var withholding = false
    /// What the latest update left for the next, if it left a search for
    /// later; `nil` after any other update, which is nearly all of them.
    /// The next update, if it is shown the same world with no time passed,
    /// is the rest of that one: it is not held by inertia for what the
    /// first part began, and it answers for the reason the first part had
    /// to search.
    @usableFromInline var unfinished: GOAPAgentUnfinishedUpdate?
    /// The searches of the update in hand that were no answer: told to stop,
    /// not begun because the update's time was already up, or begun on what
    /// little of it was left.
    @usableFromInline var unanswered: [GOAPGoalFailure<Action>] = []
    /// States expanded so far by the searches of the update in hand: how
    /// much of the update's allowance has gone.
    @usableFromInline var spent = 0
    /// Goals the last update owes a search with a whole allowance: the ones
    /// it did not get to, or gave only what was left of its time.
    @usableFromInline var owed: Set<String> = []
    /// Whether the update in hand began owing.
    @usableFromInline var owing = false
    /// Goals whose search had a whole allowance and was stopped all the
    /// same. They stand aside while an update owes other goals theirs, so
    /// that one goal too hard for the time does not take every update's
    /// time from the goals after it.
    @usableFromInline var setAside: Set<String> = []
    @usableFromInline var follower: PlanFollower<Action>?
    @usableFromInline var runningSince = 0
    @usableFromInline var heldLastUpdate = false
    /// A ban ran out while inertia held the running action.
    @usableFromInline var banLiftedWhileHeld = false

    @usableFromInline var pendingFailure = false
    @usableFromInline var pendingReset = false
    @usableFromInline var pendingReconsider = false
    @usableFromInline var pendingReplan = false
    @usableFromInline var goalsTouched = false
    /// The running goal was given other conditions under its name.
    @usableFromInline var runningGoalRewritten = false
    @usableFromInline var configChanged = false
    @usableFromInline var configVersion = 0
    @usableFromInline var banVersion = 0

    @usableFromInline var satisfiedGoals: Set<String> = []
    @usableFromInline var attempts: [Attempt] = []
    @usableFromInline var bans: [GOAPActionBan] = []
    @usableFromInline var failureCounts: [String: Int] = [:]
    /// Goals whose search was put off because of `policy.retryInterval`,
    /// with the time at which it may run. The update that reaches one of
    /// those times looks at the goals again even if nothing else has changed.
    @usableFromInline var deferrals: [String: Int] = [:]

    /// The last search for a goal, and what that search depended on. While
    /// the state, the configuration and the bans are what they were, it
    /// answers for the goal without another search.
    @usableFromInline
    struct Attempt: Sendable {
        @usableFromInline let goal: String
        @usableFromInline let state: State
        @usableFromInline let configVersion: Int
        @usableFromInline let banVersion: Int
        @usableFromInline let time: Int
        /// The plan that was found. `nil` when the search failed.
        @usableFromInline let plan: GOAPPlan<Action>?
        /// The failed search. `nil` when a plan was found.
        @usableFromInline let failure: GOAPSearchReport<Action>?

        @inlinable
        init(
            goal: String, state: State, configVersion: Int, banVersion: Int, time: Int,
            plan: GOAPPlan<Action>?, failure: GOAPSearchReport<Action>?
        ) {
            self.goal = goal
            self.state = state
            self.configVersion = configVersion
            self.banVersion = banVersion
            self.time = time
            self.plan = plan
            self.failure = failure
        }
    }

    // MARK: Creating an agent

    /// Creates an agent that plans over a fixed set of actions.
    ///
    /// The planner is handed the list itself. It can go through a list
    /// before searching and turn away a goal the facts rule out, and it
    /// keeps track of a list's actions by their place, not their name — so
    /// give the agent a list where the actions do not depend on the state.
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
        fixedActions = actions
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
    /// conditions changed under the same name is planned for afresh, the
    /// running goal included. For other states the agent cannot tell whether
    /// conditions changed: the next update re-reads which goals hold and
    /// whether the running plan still reaches its goal, which takes no
    /// search, but a goal it had found no plan for is not searched again just
    /// because it was passed in again. Call `reconsider()` as well if you
    /// changed what such a goal asks for. Conditions that are not equal to
    /// themselves, as with a NaN inside, count as ones that cannot be
    /// compared; inside a dictionary a NaN goes unnoticed and makes the goal
    /// look rewritten on every call, so keep NaN out of conditions.
    public mutating func setGoals(_ newGoals: [GOAPGoal<State>]) {
        // The conditions are compared where their type allows it, whatever
        // the caller knows about that type at the place of the call. A goal
        // is compared with the one that had its place, or else its name.
        var known: [String: State.Conditions] = [:]
        for goal in goals where known[goal.name] == nil { known[goal.name] = goal.conditions }

        var rewritten: Set<String> = []
        var provablyTheSame = goals.count == newGoals.count
        for (position, goal) in newGoals.enumerated() {
            var previous = known[goal.name]
            if position < goals.count {
                let old = goals[position]
                if old.name == goal.name {
                    previous = old.conditions
                    if old.priority != goal.priority { provablyTheSame = false }
                } else {
                    provablyTheSame = false
                }
            }
            guard let previous else { continue }
            switch Self.differ(previous, goal.conditions) {
            case true?:
                rewritten.insert(goal.name)
                provablyTheSame = false
            case false?:
                break
            case nil:
                provablyTheSame = false
            }
        }
        guard !provablyTheSame else { return }

        let before = goals.map { Signature(name: $0.name, priority: $0.priority) }
        let after = newGoals.map { Signature(name: $0.name, priority: $0.priority) }
        goals = newGoals
        goalsTouched = true

        // The running goal is compared with what it asked for when its plan
        // was made, so that taking it away and putting it back changed in
        // separate calls is noticed too.
        if let current = currentGoal, let replacement = newGoals.first(where: { $0.name == current.name }),
           let differs = Self.differ(current.conditions, replacement.conditions) {
            runningGoalRewritten = differs
            if differs { rewritten.insert(current.name) }
        }

        if !rewritten.isEmpty {
            configChanged = true
            // What was found out about a goal that now asks for something
            // else no longer answers for it.
            attempts.removeAll { rewritten.contains($0.goal) }
            for name in rewritten { deferrals[name] = nil }
        }
        guard before != after else { return }

        configChanged = true
        let names = Set(after.map(\.name))
        attempts.removeAll { !names.contains($0.goal) }
        deferrals = deferrals.filter { names.contains($0.key) }
        if !setAside.isEmpty { setAside.formIntersection(names) }
        if !owed.isEmpty { owed.formIntersection(names) }
        satisfiedGoals.formIntersection(names)
    }

    /// Whether two conditions differ, or `nil` when their type cannot say.
    private static func differ(_ old: State.Conditions, _ new: State.Conditions) -> Bool? {
        guard let comparable = old as? any Equatable else { return nil }
        // Conditions that are not equal to themselves — a NaN somewhere
        // inside — cannot be told from changed ones by comparing.
        guard comparable.isEqual(to: old) else { return nil }
        return !comparable.isEqual(to: new)
    }

    /// Replaces the actions. The next `update` plans again; if the new plan
    /// begins with the action already running, that action simply carries on.
    /// While inertia holds the running action, the new plan waits for it.
    public mutating func setActions(_ actions: [Action]) {
        setActions(generatedBy: { _ in actions })
        fixedActions = actions
    }

    /// Gives the agent an array of its actions that no other copy of it
    /// holds. Nothing the agent does changes; what changes is that its
    /// searches no longer write to a count that the searches of every other
    /// copy, on other threads, write to as well.
    @inlinable
    mutating func takeActionsOfItsOwn() {
        if let list = fixedActions { fixedActions = list.map { $0 } }
    }

    /// Replaces the actions with ones generated per state.
    public mutating func setActions(generatedBy actionsFor: @escaping @Sendable (State) -> [Action]) {
        self.actionsFor = actionsFor
        fixedActions = nil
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
            _diagnostics._staleFailureReports += 1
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
        deferrals.removeAll()
        setAside.removeAll()
        owed.removeAll()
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
    ///   - searching: Whether this update may search. `false` makes it do
    ///     everything else and leave the searches for later.
    ///
    /// When the observed state and the configuration are what they were, an
    /// update costs one state comparison and nothing is searched, whether
    /// the agent is running, idle or stuck. `elapsed` adds up to at most
    /// `Int.max`, where `time` stays.
    ///
    /// **An update that does not search** is for a thread that cannot wait
    /// for one. It follows the plan as any update does — moves on, falls
    /// back, ends an action the world has overtaken — and uses every answer
    /// the agent remembers, but where it would have searched it does not:
    /// the goal goes without an answer, as it does when the planner is
    /// stopped, and no goal is chosen in place of one that might turn out to
    /// be the better. An agent left without a plan that way reports `.stuck`
    /// and `hasUnansweredSearches`; one that only wanted to see whether
    /// another goal should take over carries on with the plan it has. A goal
    /// the facts rule out is still turned away, which takes no search.
    ///
    /// The searches are then somebody else's. Hand a copy of the agent to
    /// another thread and update it there, with the same state and no time
    /// elapsed: that update runs them, and the copy it leaves is the agent
    /// to carry on with (see `GOAPPlanScheduler.submitUpdate`). Until it is
    /// back, leave this one alone — two copies updated apart cannot be put
    /// together again.
    ///
    /// That second update is the rest of the first. Inertia does not hold
    /// it for an action the first part began, and it decides on the goals
    /// and actions as the first part found them changed. The two together
    /// leave the agent where one update that searched would have: the same
    /// goal, plan and step, the same bans, the same searches counted. What
    /// differs is what is announced on the way. The first part cannot know
    /// what comes next: an action whose plan is over it ends, and a plan
    /// that has fallen back a step it follows there. If the second part
    /// then comes back to the action the first ended, it says to begin it
    /// again, where a single update would have let it carry on unremarked.
    /// To the agent's clock it never stopped.
    @inlinable
    @discardableResult
    public mutating func update(
        observing state: State, elapsed: Int = 1, searching: Bool = true
    ) -> GOAPAgentUpdate<Action> {
        precondition(elapsed >= 0, "GOAPAgent.update: elapsed must not be negative")
        _time = _time.addingUpTo(elapsed)
        stopIsMade = false
        withholding = !searching
        spent = 0
        // What an update that leaves its searches for later puts back, so
        // that the one which finishes it owes what this one owed.
        let owedBefore = withholding ? owed : nil
        owing = !owed.isEmpty
        if owing { owed.removeAll() }
        if !unanswered.isEmpty { unanswered.removeAll() }
        var bansLifted = liftExpiredBans()
        let goalBefore = _currentGoal?.name

        let isFirst = _lastObservation == nil
        let changed = isFirst || _lastObservation != state
        _lastObservation = state
        // The rest of an update that left its searches for later. Nothing
        // of this is looked at, update after update, unless one did.
        var resuming: GOAPAgentUnfinishedUpdate?
        if let left = unfinished {
            unfinished = nil
            if elapsed == 0 && !changed { resuming = left }
        }

        let running = _currentAction
        let searchesBefore = _diagnostics._searchCount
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
            _currentGoal = nil
            attempts.removeAll()
            bans.removeAll()
            failureCounts.removeAll()
            satisfiedGoals.removeAll()
            deferrals.removeAll()
            setAside.removeAll()
            owed.removeAll()
            owing = false
            banVersion += 1
            need = .requested
        } else if pendingFailure, let running {
            ban(running.name)
            // The plan in hand just proved it cannot be carried out as it
            // is: look for one again, even where banning is turned off.
            let failing = _currentGoal?.name
            attempts.removeAll { $0.goal == failing }
            endReason = .failed
            follower = nil
            need = .actionFailed
        }
        pendingReset = false
        pendingFailure = false

        // 2. Inertia: inside the window nothing is re-read.
        if let running, endReason == nil, resuming == nil, _time - runningSince < inertia(running) {
            heldLastUpdate = true
            if bansLifted { banLiftedWhileHeld = true }
            refreshDiagnostics()
            return GOAPAgentUpdate(
                ended: nil, started: nil, current: running, goal: _currentGoal,
                status: _status, search: nil, isHeldByInertia: true, goalChanged: false
            )
        }
        let wasHeld = heldLastUpdate
        heldLastUpdate = false
        bansLifted = bansLifted || banLiftedWhileHeld
        banLiftedWhileHeld = false
        // A search put off by `retryInterval` has come due.
        let retryDue = deferrals.contains { _time >= $0.value }
        if retryDue { deferrals = deferrals.filter { _time < $0.value } }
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
            if !deferrals.isEmpty { deferrals = deferrals.filter { !holding.contains($0.key) } }
        }

        // 4. Follow the plan.
        if var following = follower {
            let goal = goals.first(where: { $0.name == _currentGoal?.name })
            if goal == nil, evaluate || pendingReplan {
                // The goal this plan served is no longer among the goals.
                endReason = .cancelled
                mayContinue = true
                follower = nil
                _currentGoal = nil
                need = .configurationChanged
            } else if pendingReplan {
                endReason = .invalidated
                mayContinue = true
                follower = nil
                need = .configurationChanged
            } else if evaluate, let goal {
                _currentGoal = goal
                following.goal = goal.conditions
                switch following.plan.resumeIndex(from: state, goal: following.goal) {
                case following.plan.count:
                    endReason = .completed
                    follower = nil
                    _currentGoal = nil
                    need = .goalReached
                case _ where runningGoalRewritten:
                    // The plan was made for what the goal used to ask for.
                    // It may still get there, but at whatever cost: make it
                    // again.
                    endReason = .invalidated
                    mayContinue = true
                    follower = nil
                    need = .configurationChanged
                case nil:
                    endReason = .invalidated
                    mayContinue = true
                    follower = nil
                    need = .planInvalidated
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
        runningGoalRewritten = false
        if endReason == .completed, let running { failureCounts[running.name] = nil }

        // 5. While a plan is running, see whether another goal should take over.
        var reconsidered = false
        var tookOver = false
        if let following = follower, let current = _currentGoal, evaluate {
            if let (goal, plan) = challenger(to: current, following: following, in: state), !choiceWaits {
                tookOver = true
                if endReason != .completed {
                    endReason = .preempted
                    mayContinue = true
                }
                adopt(plan, for: goal, in: state)
            }
            reconsidered = _diagnostics._searchCount != searchesBefore
        }

        // 6. With no plan, choose a goal — unless nothing a choice depends on
        // has moved since the last one came up empty.
        if follower == nil, evaluate || need != nil {
            select(in: state)
        }
        if follower != nil { _status = .running }

        // 7. Work out what the caller has to stop and begin.
        let next = follower?.current
        // Whether this update leaves a search for the next to make.
        let leaves = withholding && !unanswered.isEmpty
        var ended: GOAPActionEnd<Action>?
        var started: Action?
        let sinceBefore = runningSince
        if let running {
            if let reason = endReason {
                if mayContinue, let next, next.name == running.name {
                    // The new plan begins with the action already running.
                } else {
                    ended = GOAPActionEnd(action: running, reason: reason)
                    if let next {
                        started = next
                        runningSince = _time
                    }
                }
            }
        } else if let next {
            started = next
            runningSince = _time
        }
        if let resuming, let next, started != nil, let before = resuming.ended, before == next.name,
           tookOver ? !resuming.completed : resuming.mayContinue {
            // The action the first part of this update ended is the one
            // the whole of it comes back to, and an update that searched
            // would have let it carry on: to the agent's clock it never
            // stopped, whatever was announced in between.
            runningSince = resuming.since
        }
        _currentAction = next

        var trigger: GOAPSearchTrigger?
        let searched = _diagnostics._searchCount != searchesBefore
        var why = GOAPSearchTrigger.retry
        if searched || leaves {
            if let resuming {
                // The reason belongs to the update this one finishes.
                why = resuming.trigger
            } else if let need {
                why = need
            } else if isFirst {
                why = .firstUpdate
            } else if becameUnsatisfied {
                why = .goalBecameUnsatisfied
            } else if pendingReconsider {
                why = .requested
            } else if configChanged {
                why = .configurationChanged
            } else if bansLifted && !changed {
                why = .banLifted
            } else {
                // Without a search it cannot be told whether another goal
                // was being weighed against the running one.
                let weighed = reconsidered || (leaves && follower != nil)
                why = weighed && (changed || wasHeld) ? .reconsidered : .retry
            }
            if searched { trigger = why }
        }
        if evaluate || need != nil { refreshDiagnostics() }
        pendingReconsider = false
        goalsTouched = false
        if leaves {
            // The update that finishes this one decides as this one would
            // have: on a configuration still counted as changed, owing what
            // this one owed.
            if let ended {
                unfinished = GOAPAgentUnfinishedUpdate(
                    trigger: why, ended: ended.action.name, since: sinceBefore,
                    mayContinue: mayContinue, completed: ended.reason == .completed
                )
            } else {
                // Nothing ended here: what an earlier part ended still stands.
                unfinished = GOAPAgentUnfinishedUpdate(
                    trigger: why, ended: resuming?.ended, since: resuming?.since ?? 0,
                    mayContinue: resuming?.mayContinue ?? false, completed: resuming?.completed ?? false
                )
            }
            owed = owedBefore ?? []
        } else {
            configChanged = false
        }

        return GOAPAgentUpdate(
            ended: ended, started: started, current: next, goal: _currentGoal,
            status: _status, search: trigger, isHeldByInertia: false,
            goalChanged: _currentGoal?.name != goalBefore
        )
    }

    // MARK: Choosing a goal

    /// Unsatisfied goals in the order they are tried: higher priority first,
    /// and among equals the one listed first.
    @inlinable
    func candidates() -> [GOAPGoal<State>] {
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
    @inlinable
    mutating func select(in state: State) {
        let order = candidates()
        _currentGoal = nil

        switch strategy {
        case .priority:
            for goal in order {
                let found = plan(for: goal, in: state, choosingAfresh: true)
                // A goal that went unasked may be the one to pursue: nothing
                // below it is taken up in its place.
                if choiceWaits { break }
                if let found {
                    adopt(found.plan, for: goal, in: state)
                    return
                }
            }

        case .maxUtility:
            // The first plan found leads whatever it scores: a goal of last
            // resort with priority `Int.min` scores no higher than `Int.min`.
            var best: (goal: GOAPGoal<State>, plan: GOAPPlan<Action>, score: Int)?
            for goal in order {
                let found = plan(for: goal, in: state, choosingAfresh: true)
                if choiceWaits {
                    best = nil
                    break
                }
                guard let found else { continue }
                let score = goal.utility(afterPaying: found.plan.totalCost)
                if best.map({ score > $0.score }) ?? true {
                    best = (goal, found.plan, score)
                }
            }
            if let best {
                adopt(best.plan, for: best.goal, in: state)
                return
            }
        }
        _status = candidates().isEmpty ? .idle : .stuck
    }

    /// A goal that should take over from `current`, with its plan, or `nil`.
    ///
    /// Challengers are judged by the plans the agent has for them, which may
    /// be a little old (see `plan(for:in:choosingAfresh:)`). The one that
    /// wins is planned for afresh before it is handed back, so the plan that
    /// gets adopted is always made from the state as it is now.
    @inlinable
    mutating func challenger(
        to current: GOAPGoal<State>,
        following: PlanFollower<Action>,
        in state: State
    ) -> (goal: GOAPGoal<State>, plan: GOAPPlan<Action>)? {
        let order = candidates().filter { $0.name != current.name }

        switch strategy {
        case .priority:
            // Only a goal that matters strictly more can interrupt.
            for goal in order where goal.priority > current.priority {
                let found = plan(for: goal, in: state, choosingAfresh: false)
                if choiceWaits { return nil }
                guard let found else { continue }
                if found.madeHere { return (goal, found.plan) }
                if let fresh = freshPlan(for: goal, in: state) { return (goal, fresh) }
                if choiceWaits { return nil }
            }
            return nil

        case .maxUtility:
            // The running goal is worth its priority less what is left to pay.
            let remaining = following.plan
                .replayed(from: state, startingAt: following.cursor)?.totalCost ?? 0
            // What a challenger has to beat. Like the scores it is compared
            // with, it stays inside `Int` whatever the priority and margin.
            let bar = current.utility(afterPaying: remaining)
                .addingUpTo(Swift.max(0, policy.utilitySwitchMargin))
            // Each round that does not end the loop turns one older plan
            // into a fresh answer, so there are no more rounds than goals.
            while true {
                var best: (goal: GOAPGoal<State>, plan: GOAPPlan<Action>, madeHere: Bool)?
                var bestScore = bar
                for goal in order where !satisfiedGoals.contains(goal.name) {
                    let found = plan(for: goal, in: state, choosingAfresh: false)
                    if choiceWaits { return nil }
                    guard let found else { continue }
                    let score = goal.utility(afterPaying: found.plan.totalCost)
                    if score > bestScore {
                        bestScore = score
                        best = (goal, found.plan, found.madeHere)
                    }
                }
                guard let best else { return nil }
                if best.madeHere { return (best.goal, best.plan) }
                // The leader was judged by an older plan. Plan for it afresh
                // and judge again: the fresh plan may cost more or less than
                // what was left of the old one, or not exist at all.
                _ = freshPlan(for: best.goal, in: state)
                if choiceWaits { return nil }
            }
        }
    }

    /// Whether the update in hand has to leave the choice of a goal for
    /// later: it does not search, and has met a goal it would have had to
    /// search for. A goal chosen without that answer might be dropped for
    /// another the moment it comes, so none is chosen: an agent with a plan
    /// keeps it, and one without waits.
    @inlinable var choiceWaits: Bool { withholding && !unanswered.isEmpty }

    @inlinable
    mutating func adopt(_ plan: GOAPPlan<Action>, for goal: GOAPGoal<State>, in state: State) {
        // A plan made from `state` normally resumes at 0; this skips leading
        // steps the world turns out not to need. The plan is never empty:
        // `plan(for:in:choosingAfresh:)` hands out none for a goal that holds.
        let start = plan.resumeIndex(from: state, goal: goal.conditions) ?? 0
        follower = PlanFollower(
            plan: plan,
            goal: goal.conditions,
            cursor: Swift.min(start, Swift.max(0, plan.count - 1))
        )
        _currentGoal = goal
        _status = .running
    }

    // MARK: Searching, and remembering searches

    /// A plan for `goal` from `state`, or `nil` when there is none or it is
    /// too soon to look. `madeHere` says whether the plan is the answer of a
    /// search from `state` itself.
    ///
    /// The agent remembers the last search for each goal with what it
    /// depended on, and asks the planner as rarely as that allows:
    ///
    /// - While the state, the actions, the planner and the bans are what they
    ///   were, the search still answers: its plan is handed out again, or its
    ///   failure stands.
    /// - New actions, a new planner or a change of bans can change the answer
    ///   outright, and are worth a search at once.
    /// - When only the state moved, perhaps for reasons that have nothing to
    ///   do with this goal, the goal is not searched again sooner than
    ///   `policy.retryInterval`. Until then a failed search stands, and a
    ///   plan that was found is good to judge the goal by as far as it still
    ///   fits the state as it is now: what is left of it is handed out, not
    ///   `madeHere`. A plan that no longer fits says nothing, and the goal
    ///   waits like one without a plan.
    /// - The wait is for a world that merely moved. A plan that no longer
    ///   fits is looked for again at once when the goals or the strategy
    ///   changed as well, since the goal may now be the one to pursue, and
    ///   any plan is when a goal is being chosen from scratch
    ///   (`choosingAfresh`).
    ///
    /// Whatever was put off is taken up when its time comes: see `deferrals`.
    @inlinable
    mutating func plan(
        for goal: GOAPGoal<State>,
        in state: State,
        choosingAfresh: Bool
    ) -> (plan: GOAPPlan<Action>, madeHere: Bool)? {
        if owing, setAside.contains(goal.name) {
            // This goal has had a whole update's time and was stopped. The
            // update in hand belongs to the goals the last one did not get
            // to; this one comes round again at the next.
            deferrals[goal.name] = _time
            return nil
        }
        if let attempt = attempts.first(where: { $0.goal == goal.name }),
           attempt.configVersion == configVersion, attempt.banVersion == banVersion {
            let due = attempt.time.addingUpTo(Swift.max(0, policy.retryInterval))
            if let plan = attempt.plan {
                // A remembered plan is handed out only if it still answers
                // for the goal: the world may have moved under it, and the
                // goal may have been given other conditions in a way the
                // agent had no means of noticing.
                let index = plan.resumeIndex(from: state, goal: goal.conditions)
                if attempt.state == state {
                    if index != nil { return (plan, true) }
                } else if !choosingAfresh, _time < due {
                    if let index, index < plan.count,
                       let rest = plan.replayed(from: state, startingAt: index) {
                        deferrals[goal.name] = due
                        return (rest, false)
                    }
                    if !configChanged {
                        deferrals[goal.name] = due
                        return nil
                    }
                }
            } else {
                if attempt.state == state { return nil }
                if _time < due {
                    // Not yet; come back to it when the time is up, whether
                    // or not the world moves again before then.
                    deferrals[goal.name] = due
                    return nil
                }
            }
        }
        return freshPlan(for: goal, in: state).map { ($0, true) }
    }

    /// Searches for a plan for `goal` from `state` and remembers the answer.
    /// `nil` when there is no plan — or when the goal turns out to hold.
    @inlinable
    mutating func freshPlan(for goal: GOAPGoal<State>, in state: State) -> GOAPPlan<Action>? {
        let spentBefore = spent
        let report = search(for: goal, from: state)
        setAside.remove(goal.name)
        attempts.removeAll { $0.goal == goal.name }
        // The answer is as new as it gets: nothing is owed to this goal.
        deferrals[goal.name] = nil
        if let plan = report.plan, plan.isEmpty {
            // The goal holds already: there is nothing to pursue.
            satisfiedGoals.insert(goal.name)
            return nil
        }
        if report.failure == .cancelled || report.failure == .timeLimitReached {
            // Whether the search had a whole update's time to itself, give
            // or take the states between two looks at the clock.
            let hadItsTurn = report.statistics.expandedNodes > 0 && spentBefore < GOAPSearchStop.interval
            // One that did stands aside next time; one that did not is owed.
            if hadItsTurn { setAside.insert(goal.name) } else { owed.insert(goal.name) }
            if report.failure == .cancelled || !hadItsTurn {
                // No answer at all: the planner was told to stop, or the
                // update's time was up before this search began, or nearly.
                // Nothing is remembered of it, and the goal is taken up
                // again at the next update. A search that ran out of a
                // whole update's time is another matter — that is an answer
                // of a kind, kept below like a search that ran out of
                // nodes: asking the same again, with the same time, would
                // end the same way.
                unanswered.append(GOAPGoalFailure(goal: goal.name, report: report, time: _time))
                deferrals[goal.name] = _time
                return nil
            }
        }
        attempts.append(Attempt(
            goal: goal.name, state: state, configVersion: configVersion, banVersion: banVersion,
            time: _time, plan: report.plan, failure: report.plan == nil ? report : nil
        ))
        return report.plan
    }

    /// The search for `goal`, on what is left of the update's allowance.
    @inlinable
    mutating func search(
        for goal: GOAPGoal<State>,
        from state: State
    ) -> GOAPSearchReport<Action> {
        let banned = Set(bans.map(\.name))
        var limits: GOAPSearchStop
        if withholding {
            // Not this update's to run. To everything after it that is a
            // search told to stop before it began.
            limits = GOAPSearchStop()
            limits.reason = .cancelled
        } else {
            limits = stopIsMade
                ? planner.resumeStop(deadline: stopDeadline, countdown: stopCountdown, reason: stopReason)
                : planner.makeStop()
        }
        let begun = limits.reason == nil
        let report: GOAPSearchReport<Action>
        if let fixedActions {
            report = planner.searchUnlessRuledOut(
                from: state, goal: goal.conditions,
                actions: banned.isEmpty ? fixedActions : fixedActions.filter { !banned.contains($0.name) },
                stop: &limits
            )
        } else if banned.isEmpty {
            report = planner.runSearch(
                from: state, goal: goal.conditions, actionsFor: actionsFor, trackingActions: true, stop: &limits
            )
        } else {
            let source = actionsFor
            report = planner.runSearch(from: state, goal: goal.conditions, actionsFor: { visited in
                source(visited).filter { !banned.contains($0.name) }
            }, trackingActions: true, stop: &limits)
        }
        stopIsMade = true
        stopDeadline = limits.deadline
        stopCountdown = limits.countdown
        stopReason = limits.reason
        spent = spent.addingUpTo(report.statistics.expandedNodes)
        // A search that was not begun is not a search: the last one that
        // ran stays the last. An update that leaves its searches for later
        // still gets the answers that take none — the goal holds, or the
        // facts rule it out — and those count as they do in any update.
        if begun || (withholding && report.failure != .cancelled) {
            _diagnostics._searchCount += 1
            _diagnostics._lastSearch = report
        }
        return report
    }

    // MARK: Bans

    @inlinable
    mutating func ban(_ name: String) {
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
            name: name, until: _time.addingUpTo(cooldown), consecutiveFailures: failures
        ))
        banVersion += 1
    }

    /// Drops bans whose time is up. Returns whether any was dropped.
    @inlinable
    mutating func liftExpiredBans() -> Bool {
        let now = _time
        guard bans.contains(where: { $0.until <= now }) else { return false }
        bans.removeAll { $0.until <= now }
        banVersion += 1
        return true
    }

    @inlinable
    mutating func refreshDiagnostics() {
        _diagnostics._bannedActions = bans
        var failures: [GOAPGoalFailure<Action>] = []
        for goal in candidates() {
            guard let attempt = attempts.first(where: { $0.goal == goal.name }),
                  let report = attempt.failure else { continue }
            failures.append(GOAPGoalFailure(goal: goal.name, report: report, time: attempt.time))
        }
        // And the goals this update could not get an answer for.
        for failure in unanswered where !failures.contains(where: { $0.goal == failure.goal }) {
            failures.append(failure)
        }
        _diagnostics._unplannableGoals = failures
    }

    private struct Signature: Equatable {
        let name: String
        let priority: Int
    }
}

/// What an update that left a search for later hands to the update that
/// finishes it. Made only by such an update, so that an agent carries one
/// word for it and, nearly always, nothing behind that word.
@usableFromInline
final class GOAPAgentUnfinishedUpdate: Sendable {
    /// Why the update would have searched.
    @usableFromInline let trigger: GOAPSearchTrigger
    /// The action the update announced as ended, if it did, and since when
    /// that action had been running.
    @usableFromInline let ended: String?
    @usableFromInline let since: Int
    /// Whether that action might have carried on, had the plan that follows
    /// begun with it, and whether it ended because its step was done. An
    /// update that searches knows the plan that follows and lets such an
    /// action carry on unannounced; the update that finishes this one needs
    /// these to give it back its clock.
    @usableFromInline let mayContinue: Bool
    @usableFromInline let completed: Bool

    @inlinable
    init(trigger: GOAPSearchTrigger, ended: String?, since: Int, mayContinue: Bool, completed: Bool) {
        self.trigger = trigger
        self.ended = ended
        self.since = since
        self.mayContinue = mayContinue
        self.completed = completed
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

private extension Equatable {
    /// Whether `other` is a value of this type equal to this one.
    func isEqual(to other: Any) -> Bool {
        guard let other = other as? Self else { return false }
        return self == other
    }
}

extension Int {
    /// `self + amount` for an `amount` that is not negative, held at
    /// `Int.max` where the sum would pass it.
    @inlinable
    func addingUpTo(_ amount: Int) -> Int {
        let (sum, overflowed) = addingReportingOverflow(amount)
        return overflowed ? .max : sum
    }
}

/// One plan being followed towards one goal: the single-level core of the
/// agent, kept apart so that a hierarchy can stack several of them.
@usableFromInline
struct PlanFollower<Action: GOAPAction>: Sendable {
    @usableFromInline var plan: GOAPPlan<Action>
    @usableFromInline var goal: Action.State.Conditions
    @usableFromInline var cursor: Int

    @inlinable
    init(plan: GOAPPlan<Action>, goal: Action.State.Conditions, cursor: Int) {
        self.plan = plan
        self.goal = goal
        self.cursor = cursor
    }

    @inlinable var current: Action { plan.actions[cursor] }
}
