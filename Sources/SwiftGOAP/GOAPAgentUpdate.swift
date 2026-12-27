/// What a `GOAPAgent` is doing after an update.
public enum GOAPAgentStatus: Equatable, Sendable {
    /// The agent has a plan and an action to perform.
    case running
    /// Every goal is satisfied; there is nothing to do.
    case idle
    /// At least one goal is not satisfied and no plan was found for any of
    /// them. `GOAPAgent.diagnostics` says why.
    case stuck
}

/// Why the action an agent was performing is over.
public enum GOAPActionEndReason: Equatable, Sendable {
    /// The observed world no longer needs the action: its part of the plan is
    /// done, whoever did the work.
    case completed
    /// The caller reported that the action failed.
    case failed
    /// The plan stopped fitting the observed world, or the world fell back to
    /// an earlier step of it.
    case invalidated
    /// Another goal took over.
    case preempted
    /// The agent was reset, or the goal the action served was removed.
    case cancelled
}

/// The action an update ended, and why.
public struct GOAPActionEnd<Action: GOAPAction>: Sendable {
    /// The action that is over.
    public let action: Action
    /// Why it is over.
    public let reason: GOAPActionEndReason

    @inlinable
    init(action: Action, reason: GOAPActionEndReason) {
        self.action = action
        self.reason = reason
    }
}

/// Why a search ran during an update.
public enum GOAPSearchTrigger: Equatable, Sendable {
    /// The agent's first update.
    case firstUpdate
    /// No remainder of the plan leads from the observed state to the goal.
    case planInvalidated
    /// The caller reported the current action as failed.
    case actionFailed
    /// The current goal was reached and the next one was looked for.
    case goalReached
    /// A goal that used to hold stopped holding.
    case goalBecameUnsatisfied
    /// The world changed while a plan was running, and goals that could take
    /// over were tried.
    case reconsidered
    /// Goals, actions, strategy or planner were changed.
    case configurationChanged
    /// A goal whose last search was put off or came up empty was tried again
    /// after `GOAPAgentPolicy.retryInterval`.
    case retry
    /// A ban on a failed action ran out, in a world that had not changed, and
    /// goals the action could serve were tried again.
    case banLifted
    /// `reconsider()` or `reset()` asked for it.
    case requested
}

/// What one `GOAPAgent.update` decided. Act on it in this order: stop
/// `ended`, begin `started`, perform `current`.
public struct GOAPAgentUpdate<Action: GOAPAction>: Sendable {
    /// The action that was running and is now over. Stop it first.
    public let ended: GOAPActionEnd<Action>?
    /// The action that begins with this update. Set it up next.
    public let started: Action?
    /// The action to perform now — the same as `started` on the update it
    /// begins. `nil` when the agent is idle or stuck.
    public let current: Action?
    /// The goal `current` serves.
    public let goal: GOAPGoal<Action.State>?
    /// What the agent is doing after this update.
    public let status: GOAPAgentStatus
    /// Why a search ran during this update, or `nil` if none did.
    public let search: GOAPSearchTrigger?
    /// `current` is inside its inertia window: this update changed nothing,
    /// whatever the observed state said.
    public let isHeldByInertia: Bool
    /// Whether `goal` is a different goal (by name) than before this update,
    /// counting to and from none. A goal can change without any action
    /// ending or starting: when the plan for the new goal begins with the
    /// action already running, that action simply carries on.
    public let goalChanged: Bool

    @inlinable
    init(
        ended: GOAPActionEnd<Action>?, started: Action?, current: Action?, goal: GOAPGoal<Action.State>?,
        status: GOAPAgentStatus, search: GOAPSearchTrigger?, isHeldByInertia: Bool, goalChanged: Bool
    ) {
        self.ended = ended
        self.started = started
        self.current = current
        self.goal = goal
        self.status = status
        self.search = search
        self.isHeldByInertia = isHeldByInertia
        self.goalChanged = goalChanged
    }
}

extension GOAPAgentUpdate: CustomStringConvertible {
    /// The update on one line, meant for logs: what ended, what started,
    /// what is running and for which goal.
    public var description: String {
        var parts: [String] = []
        if let ended { parts.append("ended \(ended.action.name) (\(ended.reason))") }
        if let started { parts.append("started \(started.name)") }
        switch status {
        case .running:
            parts.append("running \(current?.name ?? "?") for '\(goal?.name ?? "?")'")
        case .idle:
            parts.append("idle")
        case .stuck:
            parts.append("stuck")
        }
        if goalChanged { parts.append("goal changed") }
        if isHeldByInertia { parts.append("held by inertia") }
        if let search { parts.append("searched (\(search))") }
        return parts.joined(separator: "; ")
    }
}

/// How a `GOAPAgent` paces itself. Every duration is in the time units the
/// caller passes to `update` as `elapsed`.
public struct GOAPAgentPolicy: Equatable, Sendable {
    /// How long an action stays unavailable after the caller reports it as
    /// failed. Each failure in a row doubles it, up to `maxFailureCooldown`;
    /// the count starts over once the action completes. 0 turns banning off.
    public var failureCooldown: Int
    /// The longest a failed action stays unavailable, whatever
    /// `failureCooldown` says. 0 turns banning off, like a `failureCooldown`
    /// of 0. To ban a failed action for good, set both to `Int.max`.
    public var maxFailureCooldown: Int
    /// The least time between two searches for the same goal when only the
    /// observed state has changed in between. A search that found no plan is
    /// not repeated sooner. A plan that was found goes on standing for its
    /// goal that long, as far as it still fits the state — which is enough to
    /// tell whether the goal should take over; a goal that leads on such a
    /// plan is planned for afresh and judged again before it takes over. A
    /// plan that no longer fits says nothing, and its goal waits like one
    /// without a plan, unless the goals or the strategy changed too. A goal
    /// is never searched again while the observed state, the configuration
    /// and the set of banned actions are all what they were.
    public var retryInterval: Int
    /// Under `.maxUtility`, by how much another goal's score has to exceed
    /// the running goal's before the agent switches. Keeps two goals of
    /// nearly equal worth from taking turns.
    public var utilitySwitchMargin: Int

    /// Creates a policy. Negative values count as 0.
    public init(
        failureCooldown: Int = 30,
        maxFailureCooldown: Int = 960,
        retryInterval: Int = 1,
        utilitySwitchMargin: Int = 0
    ) {
        self.failureCooldown = failureCooldown
        self.maxFailureCooldown = maxFailureCooldown
        self.retryInterval = retryInterval
        self.utilitySwitchMargin = utilitySwitchMargin
    }
}

/// An action the agent is leaving out of its plans because it failed.
public struct GOAPActionBan: Equatable, Sendable {
    /// The `name` of the banned action.
    public let name: String
    /// The agent time at which the action becomes available again.
    public let until: Int
    /// How many times in a row the action has failed.
    public let consecutiveFailures: Int

    @inlinable
    init(name: String, until: Int, consecutiveFailures: Int) {
        self.name = name
        self.until = until
        self.consecutiveFailures = consecutiveFailures
    }
}

/// A goal the agent found no plan for, with the search that says why.
public struct GOAPGoalFailure<Action: GOAPAction>: Sendable {
    /// The `name` of the goal.
    public let goal: String
    /// The search that failed — see its `failure`, `closest` and
    /// `inapplicableActions`.
    ///
    /// An agent planning over a list of actions does not search for a goal
    /// the facts rule out (see `GOAPPlanner.checksReachability`). The report
    /// is then made without a search: `.unreachable`, nothing expanded, the
    /// start as `closest`, and as `inapplicableActions` the actions that
    /// could apply nowhere. For how near the actions get to such a goal, ask
    /// `GOAPPlanner.search`, which always searches.
    public let report: GOAPSearchReport<Action>
    /// The agent time of that search.
    public let time: Int

    @inlinable
    init(goal: String, report: GOAPSearchReport<Action>, time: Int) {
        self.goal = goal
        self.report = report
        self.time = time
    }
}

/// What a `GOAPAgent` knows about its own trouble.
public struct GOAPAgentDiagnostics<Action: GOAPAction>: Sendable {
    /// The most recent search, successful or not.
    @inlinable public var lastSearch: GOAPSearchReport<Action>? { _lastSearch }
    /// Unsatisfied goals whose last search found no plan, in the order the
    /// agent tries them. When the agent is stuck, this is the explanation.
    ///
    /// A goal the latest update got no answer for is listed too, after the
    /// others: one whose search was cancelled, or was not begun, or hardly,
    /// because the update's time was up (see `GOAPPlanner.timeBudget`). Its
    /// report says `.cancelled` or `.timeLimitReached`, and the agent takes
    /// the goal up again at a later update.
    @inlinable public var unplannableGoals: [GOAPGoalFailure<Action>] { _unplannableGoals }
    /// Actions currently left out because they failed.
    @inlinable public var bannedActions: [GOAPActionBan] { _bannedActions }
    /// How many searches the agent has run.
    @inlinable public var searchCount: Int { _searchCount }
    /// Failure reports that named an action other than the current one and
    /// were ignored.
    @inlinable public var staleFailureReports: Int { _staleFailureReports }

    // What the properties above hand out. Internal, and visible to inlined
    // code so that the agent's update, compiled into the caller's build, can
    // keep them without a call.
    @usableFromInline var _lastSearch: GOAPSearchReport<Action>?
    @usableFromInline var _unplannableGoals: [GOAPGoalFailure<Action>] = []
    @usableFromInline var _bannedActions: [GOAPActionBan] = []
    @usableFromInline var _searchCount = 0
    @usableFromInline var _staleFailureReports = 0

    @usableFromInline init() {}
}

// `print` and `dump` show the diagnostics under the names they are read by.
extension GOAPAgentDiagnostics: CustomReflectable {
    public var customMirror: Mirror {
        Mirror(self, children: [
            "lastSearch": lastSearch as Any, "unplannableGoals": unplannableGoals,
            "bannedActions": bannedActions, "searchCount": searchCount,
            "staleFailureReports": staleFailureReports,
        ], displayStyle: .struct)
    }
}
