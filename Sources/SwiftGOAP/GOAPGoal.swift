/// A goal the planner tries to satisfy.
///
/// `priority` is for callers that pick between several goals — the planner
/// itself only consumes the conditions. A higher priority typically means
/// "prefer this goal first if a plan exists for it."
public struct GOAPGoal<State: WorldState>: Sendable {
    public let name: String
    public let conditions: State.Conditions
    public let priority: Int

    public init(name: String, conditions: State.Conditions, priority: Int = 1) {
        self.name = name
        self.conditions = conditions
        self.priority = priority
    }

    /// Whether `state` already meets the goal's conditions.
    @inlinable
    public func isSatisfied(by state: State) -> Bool {
        state.satisfies(conditions)
    }

    /// What reaching the goal is worth once `cost` has been paid for it:
    /// `priority - cost`, the score `.maxUtility` ranks goals by.
    ///
    /// A priority near the ends of `Int` — `Int.min` for a goal of last resort
    /// is a natural thing to write — would carry the subtraction out of range,
    /// so the result stops at the end it was heading for instead of trapping.
    /// Goals that far down all score `Int.min` and tie with one another.
    @inlinable
    func utility(afterPaying cost: Int) -> Int {
        let (value, overflowed) = priority.subtractingReportingOverflow(cost)
        if !overflowed { return value }
        return cost > 0 ? .min : .max
    }
}
