import SwiftGOAP

// The worlds the benchmarks plan in. Each one comes in the two state
// representations wherever both can express it, built so that the two pose
// the same problem: the same facts, the same actions in the same order, the
// same costs.

typealias Flat = BasicAction<BooleanWorldState>
typealias Rich = BasicAction<RichWorldState>

/// A planning problem: where to start, what to reach, what there is to do.
struct Problem<Action: GOAPAction> {
    let start: Action.State
    let goal: Action.State.Conditions
    let actions: [Action]
}

private func key(_ fact: Int) -> String { "f\(fact)" }

private func richState(_ facts: [(Int, Bool)]) -> RichWorldState {
    RichWorldState(Dictionary(uniqueKeysWithValues: facts.map { (key($0.0), StateValue.bool($0.1)) }))
}

private func richConditions(_ facts: [(Int, Bool)]) -> [String: StateCondition] {
    Dictionary(uniqueKeysWithValues: facts.map { (key($0.0), StateCondition.equals(.bool($0.1))) })
}

private func richEffects(_ facts: [(Int, Bool)]) -> [String: StateEffect] {
    Dictionary(uniqueKeysWithValues: facts.map { (key($0.0), StateEffect.set(.bool($0.1))) })
}

/// A problem stated once, as lists of facts, and turned into either
/// representation.
struct FactProblem {
    struct Step {
        let name: String
        let cost: Int
        let needs: [(Int, Bool)]
        let gives: [(Int, Bool)]
    }

    let start: [(Int, Bool)]
    let goal: [(Int, Bool)]
    let steps: [Step]

    var flat: Problem<Flat> {
        Problem(
            start: BooleanWorldState.facts(start),
            goal: BooleanWorldState.facts(goal),
            actions: steps.map {
                Flat(
                    name: $0.name, cost: $0.cost,
                    preconditions: BooleanWorldState.facts($0.needs),
                    effects: BooleanWorldState.facts($0.gives)
                )
            }
        )
    }

    var rich: Problem<Rich> {
        Problem(
            start: richState(start),
            goal: richConditions(goal),
            actions: steps.map {
                Rich(
                    name: $0.name, cost: $0.cost,
                    preconditions: richConditions($0.needs),
                    effects: richEffects($0.gives)
                )
            }
        )
    }
}

enum Domains {
    /// Pick the gun up, load it, shoot: the three-step plan every GOAP
    /// introduction starts with, with two actions that lead nowhere useful.
    /// Facts: 0=hasGun 1=gunLoaded 2=enemyDead 3=hasKnife 4=atCover
    static let combat = FactProblem(
        start: (0...4).map { ($0, false) },
        goal: [(2, true)],
        steps: [
            .init(name: "pickUpGun", cost: 1, needs: [(0, false)], gives: [(0, true)]),
            .init(name: "loadGun", cost: 1, needs: [(0, true), (1, false)], gives: [(1, true)]),
            .init(name: "shoot", cost: 1, needs: [(0, true), (1, true)], gives: [(2, true), (1, false)]),
            .init(name: "takeCover", cost: 1, needs: [(4, false)], gives: [(4, true)]),
            .init(name: "stab", cost: 9, needs: [(3, true)], gives: [(2, true)]),
        ]
    )

    /// `length` actions, each needing what the one before it delivers: one
    /// route to the goal, `length` steps long. The search has nothing to
    /// choose between, so this is the cost of the machinery per step.
    static func chain(_ length: Int) -> FactProblem {
        FactProblem(
            start: (0...length).map { ($0, $0 == 0) },
            goal: [(length, true)],
            steps: (0..<length).map {
                .init(name: "step\($0)", cost: 1, needs: [($0, true), ($0 + 1, false)], gives: [($0 + 1, true)])
            }
        )
    }

    /// `width` actions that can all be taken from the start, one of which
    /// reaches the goal: a one-step plan found among many successors. What
    /// grows with `width` is the work per action offered — testing its
    /// preconditions, applying it, filing the state it leads to. Each action
    /// leads to a state of its own (it switches on a pair of the first
    /// fifteen facts no other action switches on), so none of that work is
    /// saved by two actions arriving at the same place.
    ///
    /// `facts` is how many facts the state holds. Only sixteen take part
    /// whatever it is; the rest are carried along, as the facts of a real
    /// agent that this decision does not touch. A representation that
    /// copies its state to change it pays for them all the same.
    static func fan(_ width: Int, facts: Int = 16) -> FactProblem {
        var pairs: [(Int, Int)] = []
        for first in 0..<15 {
            for second in (first + 1)..<15 { pairs.append((first, second)) }
        }
        precondition(width - 1 <= pairs.count && facts >= 16)
        return FactProblem(
            start: (0..<facts).map { ($0, false) },
            goal: [(15, true)],
            steps: (0..<width).map {
                $0 == width - 1
                    ? .init(name: "option\($0)", cost: 1, needs: [], gives: [(15, true)])
                    : .init(name: "option\($0)", cost: 3, needs: [], gives: [(pairs[$0].0, true), (pairs[$0].1, true)])
            }
        )
    }

    /// Ten facts that can each be switched on, and a goal nothing delivers:
    /// the search has to visit all 1024 states before it can say so.
    static let exhaustive = FactProblem(
        start: (0...10).map { ($0, false) },
        goal: [(10, true)],
        steps: (0..<10).map { .init(name: "switch\($0)", cost: 1, needs: [($0, false)], gives: [($0, true)]) }
    )

    /// `count` problems drawn at random from a fixed seed: `actions` actions
    /// over `facts` facts, each action reading and writing a few of them at
    /// random costs. Some have plans of several steps, some have none, and
    /// the searches branch — a load closer to a real action set than any of
    /// the tidy shapes above.
    static func random(count: Int = 20, facts: Int = 14, actions: Int = 24, seed: UInt64 = 42) -> [FactProblem] {
        var generator = SeededGenerator(seed: seed)
        return (0..<count).map { _ in
            let steps: [FactProblem.Step] = (0..<actions).map { index in
                var needs: [(Int, Bool)] = []
                var gives: [(Int, Bool)] = []
                for fact in 0..<facts {
                    if Int.random(in: 0..<7, using: &generator) == 0 {
                        needs.append((fact, Bool.random(using: &generator)))
                    }
                    if Int.random(in: 0..<7, using: &generator) == 0 {
                        gives.append((fact, Bool.random(using: &generator)))
                    }
                }
                return .init(
                    name: "a\(index)", cost: Int.random(in: 1...4, using: &generator),
                    needs: needs, gives: gives
                )
            }
            let start = (0..<facts).map { ($0, Bool.random(using: &generator)) }
            let goal = (0..<facts).filter { $0 % 2 == 0 }.map { ($0, Bool.random(using: &generator)) }
            return FactProblem(start: start, goal: goal, steps: steps)
        }
    }

    /// A wider world than the others: 40 facts and 72 actions, most of them
    /// beside the point. Four chores have to be done, each needing a tool
    /// fetched first and used up by the chore — a plan of eight steps that
    /// can be interleaved many ways, so the search visits a couple of
    /// hundred states. At every one of them it weighs all 72 actions: the
    /// eight that matter, 32 that can always be taken but cost too much to
    /// be worth it, and 32 whose preconditions never hold.
    /// Facts: 0…3 tools, 4…7 chores done, 8…39 everything else.
    static let outpost: FactProblem = {
        var steps: [FactProblem.Step] = []
        for chore in 0..<4 {
            steps.append(.init(name: "fetch\(chore)", cost: 1, needs: [(chore, false)], gives: [(chore, true)]))
            steps.append(.init(
                name: "do\(chore)", cost: 1,
                needs: [(chore, true), (4 + chore, false)], gives: [(4 + chore, true), (chore, false)]
            ))
        }
        for other in 8..<40 {
            steps.append(.init(name: "tinker\(other)", cost: 8, needs: [(other, false)], gives: [(other, true)]))
        }
        for index in 0..<32 {
            steps.append(.init(
                name: "combine\(index)", cost: 2,
                needs: [(8 + index, true), (8 + (index + 5) % 32, true)],
                gives: [(4 + index % 4, true)]
            ))
        }
        return FactProblem(
            start: (0..<40).map { ($0, false) },
            goal: (4..<8).map { ($0, true) },
            steps: steps
        )
    }()
    static let outpostPlanLength = 8

    /// Numbers, which only `RichWorldState` has: gather wood and ore, smelt,
    /// forge, until there are three tools. Effects add and subtract, the
    /// goal is a threshold, and the plan repeats actions.
    static let crafting = Problem<Rich>(
        start: RichWorldState(["wood": 0, "ore": 0, "ingots": 0, "tools": 0]),
        goal: ["tools": .greaterThanOrEqual(3)],
        actions: [
            Rich(name: "chop", cost: 1, preconditions: ["wood": .lessThan(4)], effects: ["wood": .add(2)]),
            Rich(name: "mine", cost: 2, preconditions: ["ore": .lessThan(4)], effects: ["ore": .add(2)]),
            Rich(
                name: "smelt", cost: 1,
                preconditions: ["ore": .greaterThanOrEqual(1), "wood": .greaterThanOrEqual(1)],
                effects: ["ore": .subtract(1), "wood": .subtract(1), "ingots": .add(1)]
            ),
            Rich(
                name: "forge", cost: 1,
                preconditions: ["ingots": .greaterThanOrEqual(1), "wood": .greaterThanOrEqual(1)],
                effects: ["ingots": .subtract(1), "wood": .subtract(1), "tools": .add(1)]
            ),
        ]
    )
}

// MARK: - A state of mixed kinds

/// A trader's errand, in a state that mixes kinds the way a game's does: 30
/// yes-or-no facts and 6 numbers. Buy goods at home, fly them to market, sell,
/// fly back — eight steps to a goal that is a sum of money, and the only
/// plan there is: refuelling on the way would leave too little money.
///
/// A flight costs more on a low tank, so the cost of the two flying actions
/// is read from the state wherever they are tried. The flight home is made
/// on a low tank, which makes the plan cost 13 and not 12. A dozen chores
/// can be done at any time and are never part of the plan, but each is cheap
/// enough to be tried before the plan is found, and they are most of what
/// the search does: it expands 108 nodes, and would expand 37 without them.
enum Trade {
    /// An action whose cost may depend on the fuel left.
    struct Step: GOAPAction {
        typealias State = RichWorldState

        let base: Rich
        let thirsty: Bool

        var name: String { base.name }
        var cost: Int { base.cost }
        var preconditions: [String: StateCondition] { base.preconditions }
        var effects: [String: StateEffect] { base.effects }
        var minimumCost: Int { base.cost }

        func cost(in state: RichWorldState) -> Int {
            guard thirsty, let fuel = state.values["fuel"]?.numeric, fuel < 20 else { return base.cost }
            return base.cost + 1
        }
    }

    static let chores = (0..<26).map { "chore\($0)" }

    static let start: RichWorldState = {
        var values: [String: StateValue] = [
            "docked": true, "atHome": true, "atMarket": false, "hasCargo": false,
            "credits": 100, "fuel": 25, "hull": 100, "reputation": 0, "trips": 0, "cargoValue": 0,
        ]
        for chore in chores { values[chore] = false }
        return RichWorldState(values)
    }()

    static let goal: [String: StateCondition] = [
        "credits": .greaterThanOrEqual(170), "atHome": .equals(true), "docked": .equals(true),
    ]

    static let planLength = 8

    static let actions: [Step] = {
        func step(
            _ name: String, cost: Int = 1, thirsty: Bool = false,
            _ needs: [String: StateCondition], _ gives: [String: StateEffect]
        ) -> Step {
            Step(base: Rich(name: name, cost: cost, preconditions: needs, effects: gives), thirsty: thirsty)
        }
        var all = [
            step("buyGoods",
                 ["docked": .equals(true), "atHome": .equals(true), "hasCargo": .equals(false),
                  "credits": .greaterThanOrEqual(50)],
                 ["hasCargo": .set(true), "credits": .subtract(50), "cargoValue": .set(120)]),
            step("undock", ["docked": .equals(true)], ["docked": .set(false)]),
            step("dock", ["docked": .equals(false)], ["docked": .set(true)]),
            step("flyToMarket", cost: 3, thirsty: true,
                 ["docked": .equals(false), "atHome": .equals(true), "fuel": .greaterThanOrEqual(10)],
                 ["atHome": .set(false), "atMarket": .set(true), "fuel": .subtract(10), "hull": .subtract(1)]),
            step("flyHome", cost: 3, thirsty: true,
                 ["docked": .equals(false), "atMarket": .equals(true), "fuel": .greaterThanOrEqual(10)],
                 ["atMarket": .set(false), "atHome": .set(true), "fuel": .subtract(10), "hull": .subtract(1),
                  "trips": .add(1)]),
            step("sellGoods",
                 ["docked": .equals(true), "atMarket": .equals(true), "hasCargo": .equals(true)],
                 ["hasCargo": .set(false), "credits": .add(120), "reputation": .add(1), "cargoValue": .set(0)]),
            step("refuel", cost: 2,
                 ["docked": .equals(true), "credits": .greaterThanOrEqual(20), "fuel": .lessThanOrEqual(40)],
                 ["fuel": .add(20), "credits": .subtract(20)]),
            step("repair", cost: 4,
                 ["docked": .equals(true), "hull": .lessThan(100), "credits": .greaterThanOrEqual(10)],
                 ["hull": .set(100), "credits": .subtract(10)]),
        ]
        for chore in chores.prefix(12) {
            all.append(step("do " + chore, cost: 9, [chore: .equals(false)], [chore: .set(true)]))
        }
        return all
    }()
}

// MARK: - A hierarchy

/// A squad member's task set: take cover, engage, report in. "engage" is a
/// sub-planner over shooting and stabbing, and getting the gun ready is a
/// sub-planner inside it — two levels of expansion per plan. Calling for
/// support does what "engage" does at twice the price, so the top level
/// picks "engage" first and falls back on support only when asked to
/// recover from an "engage" that could not be expanded: the gun is jammed
/// and there is no knife.
/// Facts: 0=hasGun 1=gunLoaded 2=enemyDead 3=atCover 4=reported 5=hasAmmo
/// 6=hasKnife 7=wounded 8=gunJammed. Facts 16 and up belong to nobody: they
/// stand for everything else an agent knows that these tasks never look at.
enum Squad {
    private static func act(_ name: String, cost: Int = 1, _ needs: [(Int, Bool)], _ gives: [(Int, Bool)]) -> Flat {
        Flat(name: name, cost: cost, preconditions: .facts(needs), effects: .facts(gives))
    }

    static let arm = GOAPSubPlanner<Flat>(
        name: "arm", cost: 2,
        preconditions: .facts([]),
        effects: .facts([(0, true), (1, true)]),
        children: [
            .primitive(act("pickUpGun", [(0, false)], [(0, true)])),
            .primitive(act("findAmmo", cost: 2, [(5, false)], [(5, true)])),
            .primitive(act("loadGun", [(0, true), (1, false), (5, true)], [(1, true), (5, false)])),
        ]
    )

    static let engage = GOAPSubPlanner<Flat>(
        name: "engage", cost: 3,
        preconditions: .facts([(3, true)]),
        effects: .facts([(2, true)]),
        children: [
            .subPlanner(arm),
            .primitive(act("shoot", [(0, true), (1, true), (8, false)], [(1, false), (2, true)])),
            .primitive(act("stab", cost: 4, [(6, true), (7, false)], [(2, true)])),
            .primitive(act("bandage", cost: 2, [(7, true)], [(7, false)])),
        ]
    )

    static let tasks: [GOAPTask<Flat>] = [
        .primitive(act("takeCover", [(3, false)], [(3, true)])),
        .subPlanner(engage),
        .primitive(act("callSupport", cost: 6, [(3, true)], [(2, true)])),
        .primitive(act("radioIn", [(2, true)], [(4, true)])),
    ]

    static let goal = BooleanWorldState.facts([(4, true)])

    /// The facts each sub-planner's expansion can read or write.
    static let masks: [String: UInt64] = {
        let samples = [BooleanWorldState(bits: 0, mask: 0xFFFF)]
        return [
            "engage": GOAPSubPlanCache<Flat>.relevantMask(of: engage, sampleStates: samples),
            "arm": GOAPSubPlanCache<Flat>.relevantMask(of: arm, sampleStates: samples),
        ]
    }()

    /// How many situations the tasks tell apart: seven facts that vary.
    static let situations = 128

    /// Whether "engage" can be expanded for `member`: not with a jammed gun
    /// and no knife.
    static func canEngage(_ member: BooleanWorldState) -> Bool {
        member.get(8) == false || member.get(6) == true
    }

    /// Squad members in every situation the tasks distinguish, each carrying
    /// facts of its own that the tasks ignore — and never the same ones
    /// twice, as in a crowd where no two agents know quite the same things.
    static func member(_ index: Int) -> BooleanWorldState {
        var generator = SeededGenerator(seed: UInt64(truncatingIfNeeded: index) &* 0x9E37_79B9_7F4A_7C15 &+ 7)
        // Seven bits of the index, laid on the facts that vary: 0, 1, 3, 5,
        // 6, 7, 8. Nobody starts with the enemy dead or the report made.
        let varying: [UInt64] = [0, 1, 3, 5, 6, 7, 8]
        var relevant: UInt64 = 0
        for (bit, fact) in varying.enumerated() where (index >> bit) & 1 == 1 { relevant |= 1 << fact }
        let unrelated = generator.next() & 0xFFFF_FFFF_0000
        return BooleanWorldState(bits: relevant | unrelated, mask: 0xFFFF_FFFF_FFFF)
    }
}
