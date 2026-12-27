import SwiftGOAP

// The worlds the benchmarks plan in. Each one comes in the two state
// representations wherever both can express it, built so that the two pose
// the same problem: the same facts, the same actions in the same order, the
// same costs.

typealias Flat = BasicAction<BooleanWorldState>
typealias Rich<Fact: RichFact> = BasicAction<RichWorldState<Fact>>

/// A planning problem: where to start, what to reach, what there is to do.
struct Problem<Action: GOAPAction> {
    let start: Action.State
    let goal: Action.State.Conditions
    let actions: [Action]
}

// MARK: - Facts for a RichWorldState

/// A `RichWorldState` has its facts fixed by a type. The problems here are
/// stated by fact number and come in many sizes, so they are given one type
/// of boolean facts per size: `Flags40` is forty yes-or-no facts, numbered.
/// The size is the size of the state — a schema of 200 facts is what "a
/// state of 200 facts" means — so each problem uses the type that fits it.
protocol Flags: RichFact {
    init(rawValue: Int)
    var rawValue: Int { get }
    static var count: Int { get }
}

extension Flags {
    var factIndex: Int { rawValue }
    var kind: FactKind { .bool }
    static var allCases: [Self] { (0..<count).map { Self(rawValue: $0) } }
}

struct Flags5: Flags { let rawValue: Int; static let count = 5; static let schema = RichSchema<Flags5>() }
struct Flags6: Flags { let rawValue: Int; static let count = 6; static let schema = RichSchema<Flags6>() }
struct Flags11: Flags { let rawValue: Int; static let count = 11; static let schema = RichSchema<Flags11>() }
struct Flags14: Flags { let rawValue: Int; static let count = 14; static let schema = RichSchema<Flags14>() }
struct Flags16: Flags { let rawValue: Int; static let count = 16; static let schema = RichSchema<Flags16>() }
struct Flags21: Flags { let rawValue: Int; static let count = 21; static let schema = RichSchema<Flags21>() }
struct Flags40: Flags { let rawValue: Int; static let count = 40; static let schema = RichSchema<Flags40>() }
struct Flags48: Flags { let rawValue: Int; static let count = 48; static let schema = RichSchema<Flags48>() }
struct Flags64: Flags { let rawValue: Int; static let count = 64; static let schema = RichSchema<Flags64>() }
struct Flags100: Flags { let rawValue: Int; static let count = 100; static let schema = RichSchema<Flags100>() }
struct Flags200: Flags { let rawValue: Int; static let count = 200; static let schema = RichSchema<Flags200>() }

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

    /// The problem on a `RichWorldState` whose facts are `Facts`, which has
    /// to be exactly as large as the problem's state.
    func rich<Facts: Flags>(_: Facts.Type) -> Problem<Rich<Facts>> {
        precondition(start.count == Facts.count, "this problem has \(start.count) facts, \(Facts.self) has \(Facts.count)")
        func keyed<Value>(_ list: [(Int, Bool)], _ make: (Bool) -> Value) -> [Facts: Value] {
            Dictionary(uniqueKeysWithValues: list.map { (Facts(rawValue: $0.0), make($0.1)) })
        }
        return Problem(
            start: RichWorldState(keyed(start) { .bool($0) }),
            goal: RichConditions(keyed(goal) { .equals(.bool($0)) }),
            actions: steps.map {
                Rich(
                    name: $0.name, cost: $0.cost,
                    preconditions: RichConditions(keyed($0.needs) { .equals(.bool($0)) }),
                    effects: RichEffects(keyed($0.gives) { .set(.bool($0)) })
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
    static let crafting = Problem<Rich<Craft>>(
        start: [.wood: 0, .ore: 0, .ingots: 0, .tools: 0],
        goal: [.tools: .atLeast(3)],
        actions: [
            Rich(name: "chop", cost: 1, preconditions: [.wood: .lessThan(4)], effects: [.wood: .add(2)]),
            Rich(name: "mine", cost: 2, preconditions: [.ore: .lessThan(4)], effects: [.ore: .add(2)]),
            Rich(
                name: "smelt", cost: 1,
                preconditions: [.ore: .atLeast(1), .wood: .atLeast(1)],
                effects: [.ore: .subtract(1), .wood: .subtract(1), .ingots: .add(1)]
            ),
            Rich(
                name: "forge", cost: 1,
                preconditions: [.ingots: .atLeast(1), .wood: .atLeast(1)],
                effects: [.ingots: .subtract(1), .wood: .subtract(1), .tools: .add(1)]
            ),
        ]
    )
}

/// What the crafting problem counts.
enum Craft: Int, RichFact {
    case wood, ore, ingots, tools

    var kind: FactKind { .number }
    static let schema = RichSchema<Craft>()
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
    /// Thirty yes-or-no facts — four that matter and 26 chores — then six
    /// numbers.
    struct Fact: RichFact {
        let rawValue: Int
        var factIndex: Int { rawValue }
        var kind: FactKind { rawValue < 30 ? .bool : .number }
        static var allCases: [Fact] { (0..<36).map(Fact.init) }
        static let schema = RichSchema<Fact>()

        static let docked = Fact(rawValue: 0), atHome = Fact(rawValue: 1)
        static let atMarket = Fact(rawValue: 2), hasCargo = Fact(rawValue: 3)
        static func chore(_ number: Int) -> Fact { Fact(rawValue: 4 + number) }
        static let credits = Fact(rawValue: 30), fuel = Fact(rawValue: 31), hull = Fact(rawValue: 32)
        static let reputation = Fact(rawValue: 33), trips = Fact(rawValue: 34), cargoValue = Fact(rawValue: 35)
    }

    /// An action whose cost may depend on the fuel left.
    struct Step: GOAPAction {
        typealias State = RichWorldState<Fact>

        let base: Rich<Fact>
        let thirsty: Bool

        var name: String { base.name }
        var cost: Int { base.cost }
        var preconditions: RichConditions<Fact> { base.preconditions }
        var effects: RichEffects<Fact> { base.effects }
        var minimumCost: Int { base.cost }

        func cost(in state: RichWorldState<Fact>) -> Int {
            guard thirsty, let fuel = state.number(.fuel), fuel < 20 else { return base.cost }
            return base.cost + 1
        }
    }

    static let start: RichWorldState<Fact> = {
        var state: RichWorldState<Fact> = [
            .docked: true, .atHome: true, .atMarket: false, .hasCargo: false,
            .credits: 100, .fuel: 25, .hull: 100, .reputation: 0, .trips: 0, .cargoValue: 0,
        ]
        for chore in 0..<26 { state[.chore(chore)] = false }
        return state
    }()

    static let goal: RichConditions<Fact> = [.credits: .atLeast(170), .atHome: true, .docked: true]

    static let planLength = 8

    static let actions: [Step] = {
        func step(
            _ name: String, cost: Int = 1, thirsty: Bool = false,
            _ needs: RichConditions<Fact>, _ gives: RichEffects<Fact>
        ) -> Step {
            Step(base: Rich(name: name, cost: cost, preconditions: needs, effects: gives), thirsty: thirsty)
        }
        var all = [
            step("buyGoods",
                 [.docked: true, .atHome: true, .hasCargo: false, .credits: .atLeast(50)],
                 [.hasCargo: true, .credits: .subtract(50), .cargoValue: 120]),
            step("undock", [.docked: true], [.docked: false]),
            step("dock", [.docked: false], [.docked: true]),
            step("flyToMarket", cost: 3, thirsty: true,
                 [.docked: false, .atHome: true, .fuel: .atLeast(10)],
                 [.atHome: false, .atMarket: true, .fuel: .subtract(10), .hull: .subtract(1)]),
            step("flyHome", cost: 3, thirsty: true,
                 [.docked: false, .atMarket: true, .fuel: .atLeast(10)],
                 [.atMarket: false, .atHome: true, .fuel: .subtract(10), .hull: .subtract(1), .trips: .add(1)]),
            step("sellGoods",
                 [.docked: true, .atMarket: true, .hasCargo: true],
                 [.hasCargo: false, .credits: .add(120), .reputation: .add(1), .cargoValue: 0]),
            step("refuel", cost: 2,
                 [.docked: true, .credits: .atLeast(20), .fuel: .atMost(40)],
                 [.fuel: .add(20), .credits: .subtract(20)]),
            step("repair", cost: 4,
                 [.docked: true, .hull: .lessThan(100), .credits: .atLeast(10)],
                 [.hull: 100, .credits: .subtract(10)]),
        ]
        for chore in 0..<12 {
            all.append(step("do chore\(chore)", cost: 9, [.chore(chore): false], [.chore(chore): true]))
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

    static func makeArm() -> GOAPSubPlanner<Flat> {
        GOAPSubPlanner<Flat>(
            name: "arm", cost: 2,
            preconditions: .facts([]),
            effects: .facts([(0, true), (1, true)]),
            children: [
                .primitive(act("pickUpGun", [(0, false)], [(0, true)])),
                .primitive(act("findAmmo", cost: 2, [(5, false)], [(5, true)])),
                .primitive(act("loadGun", [(0, true), (1, false), (5, true)], [(1, true), (5, false)])),
            ]
        )
    }

    static func makeEngage(arm: GOAPSubPlanner<Flat>) -> GOAPSubPlanner<Flat> {
        GOAPSubPlanner<Flat>(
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
    }

    /// The whole set made afresh: what a game pays that builds its tasks
    /// for each agent, or each time it plans.
    static func makeTasks() -> [GOAPTask<Flat>] {
        [
            .primitive(act("takeCover", [(3, false)], [(3, true)])),
            .subPlanner(makeEngage(arm: makeArm())),
            .primitive(act("callSupport", cost: 6, [(3, true)], [(2, true)])),
            .primitive(act("radioIn", [(2, true)], [(4, true)])),
        ]
    }

    static let arm = makeArm()
    static let engage = makeEngage(arm: arm)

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

/// The squad's hierarchy over a `RichWorldState` of 48 flags: `Squad`,
/// converted fact for fact, so that the two caches are asked the same thing.
enum RichSquad {
    typealias Step = Rich<Flags48>

    /// The facts a boolean state knows, each turned into what the other
    /// representation wants of it.
    private static func facts<Value>(_ state: BooleanWorldState, _ make: (Bool) -> Value) -> [Flags48: Value] {
        var result: [Flags48: Value] = [:]
        var remaining = state.mask
        while remaining != 0 {
            let fact = remaining.trailingZeroBitCount
            result[Flags48(rawValue: fact)] = make((state.bits >> UInt64(fact)) & 1 == 1)
            remaining &= remaining - 1
        }
        return result
    }

    private static func task(_ task: GOAPTask<Flat>) -> GOAPTask<Step> {
        switch task {
        case .primitive(let action):
            return .primitive(Step(
                name: action.name, cost: action.cost,
                preconditions: RichConditions(facts(action.preconditions) { .equals(.bool($0)) }),
                effects: RichEffects(facts(action.effects) { .set(.bool($0)) })
            ))
        case .subPlanner(let planner):
            return .subPlanner(subPlanner(planner))
        }
    }

    /// `Squad`'s sub-planners have fixed children, the same in any state.
    private static func subPlanner(_ planner: GOAPSubPlanner<Flat>) -> GOAPSubPlanner<Step> {
        GOAPSubPlanner(
            name: planner.name, cost: planner.cost,
            preconditions: RichConditions(facts(planner.preconditions) { .equals(.bool($0)) }),
            effects: RichEffects(facts(planner.effects) { .set(.bool($0)) }),
            children: planner.subActions(in: BooleanWorldState()).map(task)
        )
    }

    static let tasks: [GOAPTask<Step>] = Squad.tasks.map(task)
    static let goal = RichConditions<Flags48>(facts(Squad.goal) { .equals(.bool($0)) })

    static func member(_ index: Int) -> RichWorldState<Flags48> {
        RichWorldState(facts(Squad.member(index)) { .bool($0) })
    }

    /// The facts each sub-planner's expansion can read or write.
    static let relevant: [String: Set<Flags48>] = {
        let samples = [RichWorldState<Flags48>(facts(BooleanWorldState(bits: 0, mask: 0xFFFF)) { .bool($0) })]
        return [
            "engage": GOAPSubPlanCache<Step>.relevantFacts(of: subPlanner(Squad.engage), sampleStates: samples),
            "arm": GOAPSubPlanCache<Step>.relevantFacts(of: subPlanner(Squad.arm), sampleStates: samples),
        ]
    }()
}
