@testable import SwiftGOAP

/// The search as `GOAPPlanner` ran it through 0.2.0, kept as a reference.
///
/// It is the textbook arrangement: the cost so far, the step back and the
/// closed set are three tables of the standard library's, each keyed by the
/// state, and the frontier holds states. The library's search now numbers
/// the states and keeps one table of its own (`GOAPSearchTable`). The two
/// have to agree on everything a caller can see — the plan, its states and
/// cost, the statistics, the closest approach, the actions that never
/// applied — and `SearchTableTests` holds them to it on random problems.
///
/// Nothing here is meant to be fast, and nothing here should change with the
/// library: a difference between the two is a finding.
enum ReferencePlanner {
    static func search<State: WorldState, Action: GOAPAction>(
        from start: State,
        goal: State.Conditions,
        maxNodes: Int,
        actionsFor: (State) -> [Action]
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

        var gScore: [State: Int] = [start: 0]
        var cameFrom: [State: (predecessor: State, action: Action)] = [:]
        var closed: Set<State> = []

        let startDistance = start.heuristicDistance(to: goal)
        var frontier = PriorityQueue<State>()
        frontier.enqueue(start, priority: startDistance)

        var expanded = 0
        var generated = 0
        var reopened = 0
        var peakFrontier = 1

        var nearest = start
        var nearestDistance = startDistance
        var nearestCost = 0

        var offered: [String] = []
        var seen: Set<String> = []
        var applied: Set<String> = []

        func path(to target: State) -> GOAPPlan<Action> {
            var actions: [Action] = []
            var states: [State] = [target]
            var node = target
            while let previous = cameFrom[node] {
                actions.append(previous.action)
                states.append(previous.predecessor)
                node = previous.predecessor
            }
            return GOAPPlan(actions: actions.reversed(), states: states.reversed())
        }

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
                closest = path(to: nearest)
                remaining = nearestDistance
            }
            return GOAPSearchReport(
                result: result,
                statistics: GOAPSearchStatistics(
                    expandedNodes: expanded,
                    generatedNodes: generated,
                    reachedStates: gScore.count,
                    reopenedNodes: reopened,
                    peakFrontier: peakFrontier
                ),
                closest: closest,
                remainingDistance: remaining,
                inapplicableActions: offered.filter { !applied.contains($0) }
            )
        }

        while let current = frontier.dequeue() {
            if closed.contains(current) { continue }
            closed.insert(current)

            if current.satisfies(goal) { return report(.success(path(to: current))) }

            if expanded >= maxNodes { return report(.failure(.nodeLimitReached)) }
            expanded += 1

            let currentG = gScore[current] ?? .max

            for action in actionsFor(current) {
                let applies = current.satisfies(action.preconditions)
                let name = action.name
                if seen.insert(name).inserted { offered.append(name) }
                if applies { applied.insert(name) }
                guard applies else { continue }

                let next = current.applying(action.effects)
                let tentativeG = currentG + action.cost(in: current)

                if tentativeG < (gScore[next] ?? .max) {
                    gScore[next] = tentativeG
                    cameFrom[next] = (current, action)
                    if closed.remove(next) != nil { reopened += 1 }
                    let distance = next.heuristicDistance(to: goal)
                    frontier.enqueue(next, priority: tentativeG + distance)

                    generated += 1
                    if frontier.count > peakFrontier { peakFrontier = frontier.count }
                    if distance < nearestDistance
                        || (distance == nearestDistance && tentativeG < nearestCost) {
                        nearest = next
                        nearestDistance = distance
                        nearestCost = tentativeG
                    }
                }
            }
        }

        return report(.failure(.unreachable))
    }
}
