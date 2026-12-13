import SwiftGOAP
// Deliberately no Foundation import — see Package.swift.

// Numeric effects on `RichWorldState`: whole and fractional deltas, both
// signs, and a delta no `Int` can hold. The facts are an enum with its schema
// in a `static let`, as a client declares them.
enum Dig: Int, RichFact {
    case gold, stamina, heat, tired, site

    var kind: FactKind {
        switch self {
        case .gold, .stamina, .heat: return .number
        case .tired: return .bool
        case .site: return .text
        }
    }

    static let schema = RichSchema<Dig>()
}

let mine = BasicAction<RichWorldState<Dig>>(
    name: "mine", cost: 1,
    preconditions: [.stamina: .atLeast(1), .tired: false, .site: "quarry"],
    effects: [.gold: .add(1), .stamina: .subtract(1), .heat: .add(0.5)]
)
let rich = GOAPPlanner<RichWorldState<Dig>>().plan(
    from: [.gold: 0, .stamina: 5, .heat: 0.0, .tired: false, .site: "quarry"],
    goal: [.gold: .atLeast(3)],
    actions: [mine]
)
precondition(rich?.count == 3, "expected three 'mine' steps")
precondition(rich?.states.last?[.gold] == .integer(3), "whole deltas keep an integer fact an integer")
precondition(rich?.states.last?[.heat] == .real(1.5), "fractional deltas add up on a real fact")
precondition(rich?.states.last?.text(.site) == "quarry", "a text fact is carried along")

let huge = RichWorldState<Dig>([.gold: 0]).applying([.gold: .add(1e20)])
precondition(huge[.gold] == .real(1e20), "a delta no Int can hold makes the fact real")

// The bit-mask state and a two-level hierarchy.
typealias Prim = BasicAction<BooleanWorldState>
let pickUp = Prim(name: "pickUp", preconditions: BooleanWorldState(), effects: .facts([(0, true)]))
let load = Prim(name: "load", preconditions: .facts([(0, true)]), effects: .facts([(1, true)]))
let shoot = Prim(name: "shoot", preconditions: .facts([(1, true)]), effects: .facts([(2, true)]))
let arm = GOAPSubPlanner<Prim>(
    name: "arm",
    preconditions: BooleanWorldState(),
    effects: .facts([(1, true)]),
    children: [.primitive(pickUp), .primitive(load)]
)
let start = BooleanWorldState.facts([(0, false), (1, false), (2, false)])
let goal = BooleanWorldState.facts([(2, true)])
let planner = GOAPPlanner<BooleanWorldState>()

let flat = planner.search(from: start, goal: goal, actions: [pickUp, load, shoot])
precondition(flat.plan?.count == 3, "expected pickUp, load, shoot")

let hierarchical = planner.planHierarchically(
    from: start, goal: goal,
    tasks: [.subPlanner(arm), .primitive(shoot)]
)
guard case .success(let nested) = hierarchical else {
    preconditionFailure("expected a hierarchical plan")
}
precondition(nested.flattened.count == 3, "expected arm to expand into two steps before shoot")

if let plan = flat.plan, let index = plan.resumeIndex(from: plan.states[1], goal: goal) {
    precondition(index == 1, "expected to resume at the second step")
} else {
    preconditionFailure("expected a place to resume")
}

print("SwiftGOAP links and runs without Foundation: \(rich?.count ?? 0) + \(nested.flattened.count) steps")
