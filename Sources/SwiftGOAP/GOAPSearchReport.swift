/// Why a search ended without a plan.
public enum GOAPSearchFailure: Error, Equatable, Sendable {
    /// Every state the actions can reach from the start was examined and none
    /// satisfies the goal. More search would not help: the goal, the actions
    /// or the start state have to change.
    case unreachable

    /// The search stopped at `GOAPPlanner.maxNodes` expansions with states
    /// still left to try, so whether a plan exists is unknown. A higher limit
    /// may find one.
    case nodeLimitReached

    /// The search stopped because the time the planner was given for the
    /// call ran out — see `GOAPPlanner.timeBudget` — with states still left
    /// to try. Whether a plan exists is unknown.
    case timeLimitReached

    /// The search was told to stop: `GOAPPlanner.shouldStop` answered
    /// `true`, or the task it ran in was cancelled and the planner was
    /// watching for that. Whether a plan exists is unknown. It is also what
    /// a `GOAPAgent` reports for a search it was asked to leave for later
    /// (`update(observing:elapsed:searching:)`).
    case cancelled
}

extension GOAPSearchFailure: CustomStringConvertible {
    public var description: String {
        switch self {
        case .unreachable: return "goal unreachable"
        case .nodeLimitReached: return "node limit reached"
        case .timeLimitReached: return "time limit reached"
        case .cancelled: return "cancelled"
        }
    }
}

/// How much work one search did.
public struct GOAPSearchStatistics: Equatable, Sendable {
    /// States whose successors were generated. This is the number `maxNodes`
    /// limits. A state expanded again after being reopened counts each time.
    public let expandedNodes: Int

    /// Successor states put on the frontier: every time an action led to a
    /// state that was new, or reached it more cheaply than before.
    public let generatedNodes: Int

    /// Distinct states the search discovered, the start included.
    public let reachedStates: Int

    /// Times a state that had already been expanded was put back because a
    /// cheaper way to it turned up. Stays at 0 while the heuristic is
    /// consistent; a large number means the heuristic misleads the search.
    public let reopenedNodes: Int

    /// The largest the frontier grew, in entries.
    public let peakFrontier: Int

    /// Statistics come from the planner. The initializer is internal so that
    /// a later release can add a counter without breaking anyone's code.
    @inlinable
    init(
        expandedNodes: Int,
        generatedNodes: Int,
        reachedStates: Int,
        reopenedNodes: Int,
        peakFrontier: Int
    ) {
        self.expandedNodes = expandedNodes
        self.generatedNodes = generatedNodes
        self.reachedStates = reachedStates
        self.reopenedNodes = reopenedNodes
        self.peakFrontier = peakFrontier
    }
}

extension GOAPSearchStatistics: CustomStringConvertible {
    public var description: String {
        "\(expandedNodes) expanded, \(generatedNodes) generated, "
            + "\(reachedStates) states reached, \(reopenedNodes) reopened, "
            + "peak frontier \(peakFrontier)"
    }
}

/// Everything one search found out, returned by `GOAPPlanner.search`.
///
/// `plan` answers "what should the agent do"; a report also answers "why is
/// there nothing to do" and "how hard was it to find out". When there is no
/// plan, `failure` tells a goal that cannot be reached apart from a search
/// that ran out of nodes or of time or was told to stop, `closest` shows how
/// far the actions can take the agent, and `inapplicableActions` lists the
/// actions that never came into play — usually the place where the domain is
/// misconfigured.
public struct GOAPSearchReport<Action: GOAPAction>: Sendable {
    /// The plan, or the reason there is none.
    public let result: Result<GOAPPlan<Action>, GOAPSearchFailure>

    /// How much work the search did.
    public let statistics: GOAPSearchStatistics

    /// The way from the start to the state nearest the goal among those the
    /// search reached, measured by `WorldState.heuristicDistance(to:)`. Ties go
    /// to the cheaper state. When the search succeeded this is the plan itself;
    /// when it failed, `closest.states.last` is where the agent gets stuck and
    /// `remainingDistance` is how far short of the goal that is. Empty when no
    /// action brings the agent nearer than the start.
    public let closest: GOAPPlan<Action>

    /// `heuristicDistance(to:)` from the end of `closest` to the goal: 0 when a
    /// plan was found, otherwise how much of the goal is still unmet there. For
    /// the built-in states that is the number of unsatisfied facts.
    public let remainingDistance: Int

    /// Names of the actions that were offered in at least one expanded state
    /// and whose preconditions held in none of them, in the order the search
    /// first met them. After `.unreachable` every reachable state has been
    /// expanded, so these actions can never run from this start: look here
    /// first for a precondition that nothing establishes. After a success,
    /// or after `.nodeLimitReached`, `.timeLimitReached` or `.cancelled`,
    /// the search stopped early, and an action listed here may still apply
    /// in a state it never got to.
    ///
    /// Actions are told apart by `name`, so give them distinct names.
    public let inapplicableActions: [String]

    /// The plan, or `nil` when the search failed — the same value
    /// `GOAPPlanner.plan` returns.
    @inlinable
    public var plan: GOAPPlan<Action>? {
        if case .success(let plan) = result { return plan }
        return nil
    }

    /// The reason there is no plan, or `nil` when there is one.
    @inlinable
    public var failure: GOAPSearchFailure? {
        if case .failure(let failure) = result { return failure }
        return nil
    }

    /// Reports come from `GOAPPlanner.search`. The initializer is internal so
    /// that a report can gain fields later, and so that every report describes
    /// a search that actually ran.
    @inlinable
    init(
        result: Result<GOAPPlan<Action>, GOAPSearchFailure>,
        statistics: GOAPSearchStatistics,
        closest: GOAPPlan<Action>,
        remainingDistance: Int,
        inapplicableActions: [String]
    ) {
        self.result = result
        self.statistics = statistics
        self.closest = closest
        self.remainingDistance = remainingDistance
        self.inapplicableActions = inapplicableActions
    }
}

extension GOAPSearchReport: CustomStringConvertible {
    /// A one-paragraph account of the search, meant for logs.
    public var description: String {
        var text: String
        switch result {
        case .success(let plan):
            let route = plan.isEmpty
                ? "goal already satisfied"
                : "plan of \(plan.count) (cost \(plan.totalCost)): "
                    + plan.actions.map(\.name).joined(separator: ", ")
            text = "\(route); \(statistics)"
        case .failure(let failure):
            let route = closest.isEmpty
                ? "no action brings the goal nearer than the start"
                : "closest after " + closest.actions.map(\.name).joined(separator: ", ")
            text = "no plan: \(failure); \(statistics); \(route), "
                + "remaining distance \(remainingDistance)"
        }
        if !inapplicableActions.isEmpty {
            text += "; never applicable: " + inapplicableActions.joined(separator: ", ")
        }
        return text
    }
}
