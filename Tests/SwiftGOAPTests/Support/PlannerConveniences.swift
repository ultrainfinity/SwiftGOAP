@testable import SwiftGOAP

extension GOAPPlanner {
    /// What a `GOAPAgent` asks of its planner, as one call: the search unless
    /// the facts rule the goal out, with whatever the planner is set to stop
    /// for counted from now.
    func searchUnlessRuledOut<Action: GOAPAction>(
        from start: State,
        goal: State.Conditions,
        actions: [Action]
    ) -> GOAPSearchReport<Action> where Action.State == State {
        var stop = makeStop()
        return searchUnlessRuledOut(from: start, goal: goal, actions: actions, stop: &stop)
    }
}
