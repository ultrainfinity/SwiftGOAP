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
    public let action: Action
    public let reason: GOAPActionEndReason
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
    /// A goal that had no plan was tried again.
    case retry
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
    public let status: GOAPAgentStatus
    /// Why a search ran during this update, or `nil` if none did.
    public let search: GOAPSearchTrigger?
    /// `current` is inside its inertia window: this update changed nothing,
    /// whatever the observed state said.
    public let isHeldByInertia: Bool
}

/// How a `GOAPAgent` paces itself. Every duration is in the time units the
/// caller passes to `update` as `elapsed`.
public struct GOAPAgentPolicy: Equatable, Sendable {
    /// How long an action stays unavailable after the caller reports it as
    /// failed. Each failure in a row doubles it, up to `maxFailureCooldown`;
    /// the count starts over once the action completes. 0 turns banning off.
    public var failureCooldown: Int
    /// The longest a failed action stays unavailable.
    public var maxFailureCooldown: Int
    /// The least time between two searches for the same goal when the earlier
    /// one found no plan (or, under `.maxUtility`, a plan that lost). A goal
    /// is never searched again while the observed state, the configuration
    /// and the set of banned actions are all what they were.
    public var retryInterval: Int
    /// Under `.maxUtility`, by how much another goal's score has to exceed
    /// the running goal's before the agent switches. Keeps two goals of
    /// nearly equal worth from taking turns.
    public var utilitySwitchMargin: Int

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
}

/// A goal the agent found no plan for, with the search that says why.
public struct GOAPGoalFailure<Action: GOAPAction>: Sendable {
    /// The `name` of the goal.
    public let goal: String
    /// The search that failed — see its `failure`, `closest` and
    /// `inapplicableActions`.
    public let report: GOAPSearchReport<Action>
    /// The agent time of that search.
    public let time: Int
}

/// What a `GOAPAgent` knows about its own trouble.
public struct GOAPAgentDiagnostics<Action: GOAPAction>: Sendable {
    /// The most recent search, successful or not.
    public internal(set) var lastSearch: GOAPSearchReport<Action>?
    /// Unsatisfied goals whose last search found no plan, in the order the
    /// agent tries them. When the agent is stuck, this is the explanation.
    public internal(set) var unplannableGoals: [GOAPGoalFailure<Action>] = []
    /// Actions currently left out because they failed.
    public internal(set) var bannedActions: [GOAPActionBan] = []
    /// How many searches the agent has run.
    public internal(set) var searchCount = 0
    /// Failure reports that named an action other than the current one and
    /// were ignored.
    public internal(set) var staleFailureReports = 0
}
