import SwiftGOAP

// MARK: - The floor

/// What the harness itself costs: a loop that reads an array and sums it,
/// which is the frame every benchmark of a single operation is built on.
func addHarnessBenchmarks(to registry: inout Registry) {
    registry.group("harness", "the loop every one-operation benchmark is built on; a number near this one is the loop's, not the operation's")

    let numbers: [Int] = (0..<1024).map { $0 &* 31 }
    registry.add("harness", "loop over an array, nothing else") { n in
        var sum = 0
        for i in 0..<n { sum &+= numbers[i & 1023] }
        return sum
    }
}

// MARK: - Single operations on a state

// Each operation is timed two ways. The functions below call it through the
// `WorldState` protocol and nothing else: the attributes stop the compiler
// inlining them or making a copy for the concrete type, which it would
// otherwise do here, where it can see both the caller and the type. That is
// what the operation costs generic code that has not been compiled for the
// state, and it is a call that can be told from the loop around it. The
// "inlined" flavour of each Boolean benchmark is the same call written
// against the concrete type — what the planner pays, now that a client's
// build compiles it for the client's state — and in a loop this tight it is
// mostly the loop.

@inline(never) @_semantics("optimize.sil.specialize.generic.never")
private func satisfies<State: WorldState>(_ state: State, _ conditions: State.Conditions) -> Bool {
    state.satisfies(conditions)
}

@inline(never) @_semantics("optimize.sil.specialize.generic.never")
private func applying<State: WorldState>(_ effects: State.Effects, to state: State) -> State {
    state.applying(effects)
}

@inline(never) @_semantics("optimize.sil.specialize.generic.never")
private func distance<State: WorldState>(from state: State, to goal: State.Conditions) -> Int {
    state.heuristicDistance(to: goal)
}

@inline(never) @_semantics("optimize.sil.specialize.generic.never")
private func hash<Value: Hashable>(of value: Value) -> Int {
    value.hashValue
}

@inline(never) @_semantics("optimize.sil.specialize.generic.never")
private func searchHash<State: WorldState>(of state: State) -> UInt64 {
    state.searchHash
}

@inline(never) @_semantics("optimize.sil.specialize.generic.never")
private func equal<Value: Equatable>(_ value: Value, _ other: Value) -> Bool {
    value == other
}

/// The four things a search does to a state, what its table of the states
/// reached asks of one — `searchHash` and `==` — and the `hashValue` any
/// other table would, on both representations. Every iteration takes its
/// inputs from tables of 1024 random states, conditions and effects over 16
/// facts: nothing is a compile-time constant, so nothing is folded away, and
/// the branch predictor sees no pattern.
///
/// These are figures for a loop that does nothing else. Consecutive
/// iterations do not depend on each other, so a processor works on several
/// at once: read them as "so many a second", not as the delay one call adds.
func addPrimitiveBenchmarks(to registry: inout Registry) {
    registry.group(
        "state",
        "one operation on a state of 16 facts, called through the WorldState protocol as unspecialised code calls it; "
            + "\"inlined\" is the same call on the concrete type, as the planner makes it"
    )

    var generator = SeededGenerator(seed: 0x57A7E)
    let size = 1024
    let facts = 16

    func pairs(_ count: Int) -> [(Int, Bool)] {
        var chosen: [Int] = []
        while chosen.count < count {
            let fact = Int.random(in: 0..<facts, using: &generator)
            if !chosen.contains(fact) { chosen.append(fact) }
        }
        return chosen.map { ($0, Bool.random(using: &generator)) }
    }

    let stateFacts = (0..<size).map { _ in (0..<facts).map { ($0, Bool.random(using: &generator)) } }
    let conditionFacts = (0..<size).map { _ in pairs(2) }
    let effectFacts = (0..<size).map { _ in pairs(2) }
    let goalFacts = (0..<size).map { _ in pairs(4) }

    // Boolean
    let flatStates = stateFacts.map { BooleanWorldState.facts($0) }
    let flatCopies = stateFacts.map { BooleanWorldState.facts($0) }
    let flatConditions = conditionFacts.map { BooleanWorldState.facts($0) }
    let flatEffects = effectFacts.map { BooleanWorldState.facts($0) }
    let flatGoals = goalFacts.map { BooleanWorldState.facts($0) }

    // Rich: the same facts, as a type of sixteen.
    func dictionary<Value>(_ list: [(Int, Bool)], _ make: (Bool) -> Value) -> [Flags16: Value] {
        Dictionary(uniqueKeysWithValues: list.map { (Flags16(rawValue: $0.0), make($0.1)) })
    }
    let richStates = stateFacts.map { RichWorldState(dictionary($0) { StateValue.bool($0) }) }
    // Built separately, so that comparing a state with its copy compares
    // contents and cannot stop at "same storage".
    let richCopies = stateFacts.map { RichWorldState(dictionary($0) { StateValue.bool($0) }) }
    let richConditions = conditionFacts.map { RichConditions(dictionary($0) { StateCondition.equals(.bool($0)) }) }
    let richEffects = effectFacts.map { RichEffects(dictionary($0) { StateEffect.set(.bool($0)) }) }
    let richGoals = goalFacts.map { RichConditions(dictionary($0) { StateCondition.equals(.bool($0)) }) }

    let mask = size - 1

    // The two representations are asked the same questions: they have to
    // give the same answers.
    let sameAnswers: () -> String? = {
        var satisfied = 0
        for i in 0..<size {
            let flat = flatStates[i].satisfies(flatConditions[i])
            if flat != richStates[i].satisfies(richConditions[i]) { return "Boolean and Rich disagree on which conditions hold" }
            if flatStates[i].heuristicDistance(to: flatGoals[i]) != richStates[i].heuristicDistance(to: richGoals[i]) {
                return "Boolean and Rich disagree on a distance"
            }
            if flatStates[i] != flatCopies[i] || richStates[i] != richCopies[i] { return "a state differs from its copy" }
            satisfied += flat ? 1 : 0
        }
        return satisfied > 0 && satisfied < size ? nil : "the conditions should hold in some states and not in others"
    }

    registry.add("state", "satisfies (2 conditions)", variant: "Boolean", check: sameAnswers) { n in
        var sum = 0
        for i in 0..<n { sum &+= satisfies(flatStates[i & mask], flatConditions[i & mask]) ? 1 : 0 }
        return sum
    }
    registry.add("state", "satisfies (2 conditions)", variant: "Boolean, inlined") { n in
        var sum = 0
        for i in 0..<n { sum &+= flatStates[i & mask].satisfies(flatConditions[i & mask]) ? 1 : 0 }
        return sum
    }
    registry.add("state", "satisfies (2 conditions)", variant: "Rich") { n in
        var sum = 0
        for i in 0..<n { sum &+= satisfies(richStates[i & mask], richConditions[i & mask]) ? 1 : 0 }
        return sum
    }

    // Each loop reads something of the new state, so it has to be made.
    registry.add("state", "applying (2 effects)", variant: "Boolean") { n in
        var sum = 0
        for i in 0..<n { sum &+= Int(truncatingIfNeeded: applying(flatEffects[i & mask], to: flatStates[i & mask]).bits) }
        return sum
    }
    registry.add("state", "applying (2 effects)", variant: "Boolean, inlined") { n in
        var sum = 0
        for i in 0..<n { sum &+= Int(truncatingIfNeeded: flatStates[i & mask].applying(flatEffects[i & mask]).bits) }
        return sum
    }
    registry.add("state", "applying (2 effects)", variant: "Rich") { n in
        var sum = 0
        for i in 0..<n { sum &+= applying(richEffects[i & mask], to: richStates[i & mask]) == richStates[0] ? 1 : 0 }
        return sum
    }

    registry.add("state", "heuristicDistance (4 conditions)", variant: "Boolean") { n in
        var sum = 0
        for i in 0..<n { sum &+= distance(from: flatStates[i & mask], to: flatGoals[i & mask]) }
        return sum
    }
    registry.add("state", "heuristicDistance (4 conditions)", variant: "Boolean, inlined") { n in
        var sum = 0
        for i in 0..<n { sum &+= flatStates[i & mask].heuristicDistance(to: flatGoals[i & mask]) }
        return sum
    }
    registry.add("state", "heuristicDistance (4 conditions)", variant: "Rich") { n in
        var sum = 0
        for i in 0..<n { sum &+= distance(from: richStates[i & mask], to: richGoals[i & mask]) }
        return sum
    }

    // What a dictionary or a set keyed by the state pays per lookup: the
    // sub-plan cache keyed by the whole state, and any table of your own.
    registry.add("state", "hash", variant: "Boolean") { n in
        var sum = 0
        for i in 0..<n { sum &+= hash(of: flatStates[i & mask]) }
        return sum
    }
    registry.add("state", "hash", variant: "Boolean, inlined") { n in
        var sum = 0
        for i in 0..<n { sum &+= flatStates[i & mask].hashValue }
        return sum
    }
    registry.add("state", "hash", variant: "Rich") { n in
        var sum = 0
        for i in 0..<n { sum &+= hash(of: richStates[i & mask]) }
        return sum
    }

    // What the search's own table of the states it has reached pays, once
    // for every state generated.
    registry.add("state", "searchHash", variant: "Boolean") { n in
        var sum: UInt64 = 0
        for i in 0..<n { sum &+= searchHash(of: flatStates[i & mask]) }
        return Int(truncatingIfNeeded: sum)
    }
    registry.add("state", "searchHash", variant: "Boolean, inlined") { n in
        var sum: UInt64 = 0
        for i in 0..<n { sum &+= flatStates[i & mask].searchHash }
        return Int(truncatingIfNeeded: sum)
    }
    registry.add("state", "searchHash", variant: "Rich") { n in
        var sum: UInt64 = 0
        for i in 0..<n { sum &+= searchHash(of: richStates[i & mask]) }
        return Int(truncatingIfNeeded: sum)
    }

    registry.add("state", "== (equal states)", variant: "Boolean") { n in
        var sum = 0
        for i in 0..<n { sum &+= equal(flatStates[i & mask], flatCopies[i & mask]) ? 1 : 0 }
        return sum
    }
    registry.add("state", "== (equal states)", variant: "Boolean, inlined") { n in
        var sum = 0
        for i in 0..<n { sum &+= flatStates[i & mask] == flatCopies[i & mask] ? 1 : 0 }
        return sum
    }
    registry.add("state", "== (equal states)", variant: "Rich") { n in
        var sum = 0
        for i in 0..<n { sum &+= equal(richStates[i & mask], richCopies[i & mask]) ? 1 : 0 }
        return sum
    }
}

// MARK: - Planning

private func planLength<Action: GOAPAction>(_ problem: Problem<Action>, _ planner: GOAPPlanner<Action.State>) -> Int {
    planner.plan(from: problem.start, goal: problem.goal, actions: problem.actions)?.count ?? -1
}

private func expansions<Action: GOAPAction>(_ problem: Problem<Action>, _ planner: GOAPPlanner<Action.State>) -> Int {
    planner.search(from: problem.start, goal: problem.goal, actions: problem.actions).statistics.expandedNodes
}

/// The search a planning benchmark times, counted. `plan` and `search` are
/// the same search; `search` is the one that says what it did.
private func searchCounts<Action: GOAPAction>(_ problem: Problem<Action>, _ planner: GOAPPlanner<Action.State>) -> [Count] {
    counts(of: planner.search(from: problem.start, goal: problem.goal, actions: problem.actions))
}

/// Registers one problem in both representations, checking that both find a
/// plan of the length the benchmark's name promises and get there by
/// expanding the same number of nodes — the same search, on two kinds of
/// state.
/// Whether a planner as it comes turns `problem`'s goal away without a
/// search: the facts, taken one by one, could never come to what it asks.
private func isRuledOut<Action: GOAPAction>(_ problem: Problem<Action>) -> Bool {
    guard !problem.start.satisfies(problem.goal),
          let reachability = problem.start.reachability(with: problem.actions) else { return false }
    return !Action.State.mayHold(problem.goal, in: reachability)
}

private func addPair<Facts: Flags>(
    _ name: String,
    _ problem: FactProblem,
    as facts: Facts.Type,
    expecting length: Int,
    checksReachability: Bool = true,
    to registry: inout Registry
) {
    let flat = problem.flat
    let rich = problem.rich(facts)
    let flatPlanner = GOAPPlanner<BooleanWorldState>(checksReachability: checksReachability)
    let richPlanner = GOAPPlanner<RichWorldState<Facts>>(checksReachability: checksReachability)

    registry.add("planning", name, variant: "Boolean", unit: "plan", expansions: { expansions(flat, flatPlanner) },
                 counters: { searchCounts(flat, flatPlanner) }, check: {
        let found = planLength(flat, flatPlanner)
        return found == length ? nil : "expected a plan of \(length), got \(found)"
    }) { n in
        var sum = 0
        for _ in 0..<n { sum &+= planLength(flat, flatPlanner) }
        return sum
    }
    registry.add("planning", name, variant: "Rich", unit: "plan", expansions: { expansions(rich, richPlanner) },
                 counters: { searchCounts(rich, richPlanner) }, check: {
        let found = planLength(rich, richPlanner)
        if found != length { return "expected a plan of \(length), got \(found)" }
        let nodes = (expansions(flat, flatPlanner), expansions(rich, richPlanner))
        return nodes.0 == nodes.1 ? nil : "Boolean expands \(nodes.0) nodes, Rich \(nodes.1)"
    }) { n in
        var sum = 0
        for _ in 0..<n { sum &+= planLength(rich, richPlanner) }
        return sum
    }
}

func addPlanningBenchmarks(to registry: inout Registry) {
    registry.group("planning", "one call to plan(from:goal:actions:), start to finished plan")

    addPair("combat (3 steps of 5 actions)", Domains.combat, as: Flags5.self, expecting: 3, to: &registry)
    addPair("chain (5 steps)", Domains.chain(5), as: Flags6.self, expecting: 5, to: &registry)
    addPair("chain (10 steps)", Domains.chain(10), as: Flags11.self, expecting: 10, to: &registry)
    addPair("chain (20 steps)", Domains.chain(20), as: Flags21.self, expecting: 20, to: &registry)
    // More actions to weigh at each state, in a state of the same size …
    addPair("fan (1 step of 10 actions)", Domains.fan(10), as: Flags16.self, expecting: 1, to: &registry)
    addPair("fan (1 step of 30 actions)", Domains.fan(30), as: Flags16.self, expecting: 1, to: &registry)
    addPair("fan (1 step of 100 actions)", Domains.fan(100), as: Flags16.self, expecting: 1, to: &registry)
    // … and the same actions in a state four times the size.
    addPair("fan (30 actions, state of 64 facts)", Domains.fan(30, facts: 64), as: Flags64.self, expecting: 1, to: &registry)
    // … and in states too large for `BooleanWorldState` at all. These have
    // no Boolean flavour to be read against; read them against the two rows
    // above, which are the same search over fewer facts.
    func addWide<Facts: Flags>(_ facts: Facts.Type, to registry: inout Registry) {
        let wide = Domains.fan(30, facts: Facts.count).rich(facts)
        let widePlanner = GOAPPlanner<RichWorldState<Facts>>()
        registry.add("planning", "fan (30 actions, state of \(Facts.count) facts)", variant: "Rich", unit: "plan",
                     expansions: { expansions(wide, widePlanner) }, counters: { searchCounts(wide, widePlanner) }, check: {
            let found = planLength(wide, widePlanner)
            if found != 1 { return "expected a plan of 1, got \(found)" }
            // One node, thirty successors, as at any other size of state.
            let report = widePlanner.search(from: wide.start, goal: wide.goal, actions: wide.actions)
            return report.statistics.expandedNodes == 1 && report.statistics.generatedNodes == 30
                ? nil : "expected 1 node expanded and 30 generated, got \(report.statistics)"
        }) { n in
            var sum = 0
            for _ in 0..<n { sum &+= planLength(wide, widePlanner) }
            return sum
        }
    }
    addWide(Flags100.self, to: &registry)
    addWide(Flags200.self, to: &registry)
    // No plan: every one of the 1024 reachable states is expanded.
    // A goal nothing delivers, twice. With the planner's check of what the
    // facts could come to hold switched off, `plan` has to visit every state
    // to say so. As a planner comes, it says so without searching.
    addPair(
        "no plan (1024 states searched)", Domains.exhaustive, as: Flags11.self, expecting: -1,
        checksReachability: false, to: &registry
    )
    let unreachable = Domains.exhaustive.flat
    let unreachableRich = Domains.exhaustive.rich(Flags11.self)
    // The same search with a time to keep, far more than it takes: what
    // reading the clock every 64 states adds to a search that is not stopped.
    var timedPlanner = GOAPPlanner<BooleanWorldState>(checksReachability: false)
    timedPlanner.timeBudget = .seconds(60)
    registry.add("planning", "no plan (1024 states searched)", variant: "Boolean, with a time budget", unit: "plan",
                 expansions: { expansions(unreachable, timedPlanner) }, check: {
        let report = timedPlanner.search(from: unreachable.start, goal: unreachable.goal, actions: unreachable.actions)
        return report.failure == .unreachable ? nil : "expected every state searched, got \(report)"
    }) { [timedPlanner] n in
        var sum = 0
        for _ in 0..<n { sum &+= planLength(unreachable, timedPlanner) }
        return sum
    }
    let checkingPlanner = GOAPPlanner<BooleanWorldState>()
    let richFlagsPlanner = GOAPPlanner<RichWorldState<Flags11>>()
    registry.add("planning", "no plan (ruled out, nothing searched)", variant: "Boolean", unit: "plan",
                 counters: { [Count("ruledOut", isRuledOut(unreachable) ? 1 : 0)] }, check: {
        if !isRuledOut(unreachable) { return "the goal is not ruled out beforehand" }
        return checkingPlanner.plan(from: unreachable.start, goal: unreachable.goal, actions: unreachable.actions) == nil
            ? nil : "found a plan"
    }) { n in
        var sum = 0
        for _ in 0..<n { sum &+= planLength(unreachable, checkingPlanner) }
        return sum
    }
    registry.add("planning", "no plan (ruled out, nothing searched)", variant: "Rich", unit: "plan",
                 counters: { [Count("ruledOut", isRuledOut(unreachableRich) ? 1 : 0)] }, check: {
        if !isRuledOut(unreachableRich) { return "the goal is not ruled out beforehand" }
        return richFlagsPlanner.plan(
            from: unreachableRich.start, goal: unreachableRich.goal, actions: unreachableRich.actions
        ) == nil ? nil : "found a plan"
    }) { n in
        var sum = 0
        for _ in 0..<n { sum &+= planLength(unreachableRich, richFlagsPlanner) }
        return sum
    }
    // A plan of some length through a wide world: see `Domains.outpost`.
    addPair("outpost (40 facts, 72 actions)", Domains.outpost, as: Flags40.self, expecting: Domains.outpostPlanLength, to: &registry)

    let crafting = Domains.crafting
    let richPlanner = GOAPPlanner<RichWorldState<Craft>>()
    registry.add("planning", "crafting, numeric (Rich only)", unit: "plan",
                 expansions: { expansions(crafting, richPlanner) }, counters: { searchCounts(crafting, richPlanner) }, check: {
        guard let plan = richPlanner.plan(from: crafting.start, goal: crafting.goal, actions: crafting.actions) else {
            return "no plan"
        }
        return plan.actions.filter { $0.name == "forge" }.count == 3 ? nil : "expected three tools forged"
    }) { n in
        var sum = 0
        for _ in 0..<n { sum &+= planLength(crafting, richPlanner) }
        return sum
    }

    // Booleans and numbers together, and a cost read from the state.
    let tradePlanner = GOAPPlanner<RichWorldState<Trade.Fact>>()
    func tradeReport() -> GOAPSearchReport<Trade.Step> {
        tradePlanner.search(from: Trade.start, goal: Trade.goal, actions: Trade.actions)
    }
    registry.add("planning", "trade (30 flags and 6 numbers, cost read from the state)", variant: "Rich", unit: "plan",
                 expansions: { tradeReport().statistics.expandedNodes }, counters: { counts(of: tradeReport()) }, check: {
        guard let plan = tradeReport().plan else { return "no plan: \(tradeReport())" }
        if plan.count != Trade.planLength { return "expected \(Trade.planLength) steps, got \(plan.actions.map(\.name))" }
        // The second flight is made on a low tank and is charged for it.
        if plan.totalCost != 13 || plan.actions.reduce(0, { $0 + $1.cost }) != 12 {
            return "expected a cost of 13, one of it for a low tank; got \(plan.totalCost)"
        }
        // The search this row times, and no other.
        let nodes = tradeReport().statistics.expandedNodes
        return nodes == 108 ? nil : "expected 108 nodes expanded, got \(nodes)"
    }) { n in
        var sum = 0
        for _ in 0..<n {
            sum &+= tradePlanner.plan(from: Trade.start, goal: Trade.goal, actions: Trade.actions)?.count ?? -1
        }
        return sum
    }

    // A set of problems that branch: the nearest thing here to a real load.
    let problems = Domains.random()
    registry.group(
        "problem sets",
        "\(problems.count) random problems, 24 actions over 14 facts each; one iteration plans all \(problems.count)"
    )
    let setName = "\(problems.count) problems"
    let flatProblems = problems.map(\.flat)
    let richProblems = problems.map { $0.rich(Flags14.self) }
    let flatPlanner = GOAPPlanner<BooleanWorldState>(maxNodes: 20_000)
    let richSetPlanner = GOAPPlanner<RichWorldState<Flags14>>(maxNodes: 20_000)
    // The same set with every search made: most of these goals are ones
    // the facts rule out, and a planner as it comes does not search for them.
    let searchingPlanner = GOAPPlanner<BooleanWorldState>(maxNodes: 20_000, checksReachability: false)

    struct Outcome: Equatable {
        var plans = 0
        var steps = 0
        var expanded = 0
        var gaveUp = 0
    }
    func outcome<Action: GOAPAction>(_ set: [Problem<Action>], _ planner: GOAPPlanner<Action.State>) -> Outcome {
        var outcome = Outcome()
        for problem in set {
            let report = planner.search(from: problem.start, goal: problem.goal, actions: problem.actions)
            outcome.expanded += report.statistics.expandedNodes
            if let plan = report.plan {
                outcome.plans += 1
                outcome.steps += plan.count
            } else if report.failure == .nodeLimitReached {
                outcome.gaveUp += 1
            }
        }
        return outcome
    }
    func steps<Action: GOAPAction>(_ set: [Problem<Action>], _ planner: GOAPPlanner<Action.State>) -> Int {
        var steps = 0
        for problem in set {
            steps += planner.plan(from: problem.start, goal: problem.goal, actions: problem.actions)?.count ?? 0
        }
        return steps
    }

    /// What `plan` does over the set: the searches it makes, counted, and
    /// how many goals it turns away without one. `search` is what counts a
    /// search, and always searches, so it is asked only where `plan` would.
    func tally<Action: GOAPAction>(_ set: [Problem<Action>], _ planner: GOAPPlanner<Action.State>) -> [Count] {
        var tally = SearchTally()
        var ruledOut = 0
        for problem in set {
            if planner.checksReachability && isRuledOut(problem) {
                ruledOut += 1
            } else {
                tally.add(planner.search(from: problem.start, goal: problem.goal, actions: problem.actions))
            }
        }
        return tally.counts + [Count("ruledOut", ruledOut)]
    }
    /// The nodes `plan` expands over the set.
    func planned<Action: GOAPAction>(_ set: [Problem<Action>], _ planner: GOAPPlanner<Action.State>) -> Int {
        var expanded = 0
        for problem in set where !(planner.checksReachability && isRuledOut(problem)) {
            expanded += planner.search(from: problem.start, goal: problem.goal, actions: problem.actions)
                .statistics.expandedNodes
        }
        return expanded
    }

    // The two representations must agree on every problem, or they are not
    // being compared on the same work.
    let agree: () -> String? = {
        let flat = outcome(flatProblems, flatPlanner)
        let rich = outcome(richProblems, richSetPlanner)
        if flat.plans == 0 || flat.plans == flatProblems.count { return "the set should mix solvable and unsolvable problems" }
        if flat.gaveUp > 0 { return "\(flat.gaveUp) searches ran into the node limit" }
        if flat.steps != steps(flatProblems, flatPlanner) { return "search and plan disagree" }
        // Searching for every goal finds the same plans, and has more to do.
        if steps(flatProblems, searchingPlanner) != flat.steps { return "the check beforehand changed a plan" }
        if planned(flatProblems, flatPlanner) >= planned(flatProblems, searchingPlanner) {
            return "no goal in the set is ruled out beforehand"
        }
        if planned(flatProblems, flatPlanner) != planned(richProblems, richSetPlanner) {
            return "the two representations rule out different goals"
        }
        return flat == rich ? nil : "Boolean found \(flat), Rich found \(rich)"
    }

    registry.add("problem sets", setName, variant: "plan, Boolean", unit: "set",
                 expansions: { planned(flatProblems, flatPlanner) },
                 counters: { tally(flatProblems, flatPlanner) }, check: agree) { n in
        var sum = 0
        for _ in 0..<n { sum &+= steps(flatProblems, flatPlanner) }
        return sum
    }
    registry.add("problem sets", setName, variant: "plan, Rich", unit: "set",
                 expansions: { planned(richProblems, richSetPlanner) },
                 counters: { tally(richProblems, richSetPlanner) }) { n in
        var sum = 0
        for _ in 0..<n { sum &+= steps(richProblems, richSetPlanner) }
        return sum
    }
    registry.add("problem sets", setName, variant: "plan, Boolean, every search made", unit: "set",
                 expansions: { planned(flatProblems, searchingPlanner) },
                 counters: { tally(flatProblems, searchingPlanner) }) { n in
        var sum = 0
        for _ in 0..<n { sum &+= steps(flatProblems, searchingPlanner) }
        return sum
    }
    // What the report of `search` costs over a `plan` that searches every
    // time: `search` always does.
    registry.add("problem sets", setName, variant: "search, Boolean", unit: "set",
                 expansions: { outcome(flatProblems, flatPlanner).expanded }) { n in
        var sum = 0
        for _ in 0..<n {
            let found = outcome(flatProblems, flatPlanner)
            sum &+= found.steps &+ found.expanded
        }
        return sum
    }
}

// MARK: - Choosing between goals, and generated actions

/// An action that counts how often its preconditions are read. Nothing in
/// the result of choosing a goal says how many searches it took; the count
/// does, since every search here reads them the same number of times.
private struct Probe: GOAPAction {
    final class Tally: @unchecked Sendable {
        var reads = 0
    }

    typealias State = BooleanWorldState

    let base: Flat
    let tally: Tally

    var name: String { base.name }
    var cost: Int { base.cost }
    var preconditions: BooleanWorldState {
        tally.reads += 1
        return base.preconditions
    }
    var effects: BooleanWorldState { base.effects }
}

func addSelectionBenchmarks(to registry: inout Registry) {
    registry.group("goals", "plan(from:goals:actions:selectingBy:) with 8 goals, each one action away")

    // Eight goals, each reached by its own action at a cost of 10, and one
    // cheap action that reaches none of them. `.maxUtility` plans for the
    // goals from the highest priority down and skips a goal that could not
    // beat the best found so far even if it cost no more than the cheapest
    // action. Priorities twenty apart let it stop after one search;
    // priorities one apart leave every goal in the running.
    let actions = (0..<8).map {
        Flat(name: "reach\($0)", cost: 10, preconditions: .facts([($0, false)]), effects: .facts([($0, true)]))
    } + [Flat(name: "idle", cost: 1, preconditions: .facts([(8, false)]), effects: .facts([(8, true)]))]
    func goals(apart step: Int) -> [GOAPGoal<BooleanWorldState>] {
        // Listed lowest first: the order must not matter.
        (0..<8).reversed().map {
            GOAPGoal(name: "goal\($0)", conditions: .facts([($0, true)]), priority: 100 - $0 * step)
        }
    }
    let far = goals(apart: 20)
    let close = goals(apart: 1)
    let start = BooleanWorldState.facts((0...8).map { ($0, false) })
    let planner = GOAPPlanner<BooleanWorldState>()

    func chosen(_ goals: [GOAPGoal<BooleanWorldState>], _ strategy: GoalSelectionStrategy) -> Int {
        planner.plan(from: start, goals: goals, actions: actions, selectingBy: strategy)?.goal.priority ?? -1
    }
    /// How many searches choosing among `goals` takes.
    func searches(_ goals: [GOAPGoal<BooleanWorldState>], _ strategy: GoalSelectionStrategy) -> Int {
        // Counted by how often preconditions are read, so on a planner that
        // reads them for nothing but searching.
        let counting = GOAPPlanner<BooleanWorldState>(checksReachability: false)
        let tally = Probe.Tally()
        let probes = actions.map { Probe(base: $0, tally: tally) }
        _ = counting.plan(from: start, goal: goals[0].conditions, actions: probes)
        let one = tally.reads
        tally.reads = 0
        _ = counting.plan(from: start, goals: goals, actions: probes, selectingBy: strategy)
        return one > 0 && tally.reads % one == 0 ? tally.reads / one : -1
    }
    func holds(
        _ goals: [GOAPGoal<BooleanWorldState>], _ strategy: GoalSelectionStrategy, searches expected: Int
    ) -> () -> String? {
        {
            if chosen(goals, strategy) != 100 { return "expected the goal worth 100" }
            let found = searches(goals, strategy)
            return found == expected ? nil : "expected \(expected) searches, counted \(found)"
        }
    }

    func choice(_ goals: [GOAPGoal<BooleanWorldState>], _ strategy: GoalSelectionStrategy) -> () -> [Count] {
        { [Count("chosenPriority", chosen(goals, strategy)), Count("searches", searches(goals, strategy))] }
    }

    registry.add("goals", "choose a goal", variant: ".priority", unit: "choice",
                 counters: choice(far, .priority), check: holds(far, .priority, searches: 1)) { n in
        var sum = 0
        for _ in 0..<n { sum &+= chosen(far, .priority) }
        return sum
    }
    registry.add("goals", "choose a goal", variant: ".maxUtility, priorities far apart: 1 search", unit: "choice",
                 counters: choice(far, .maxUtility), check: holds(far, .maxUtility, searches: 1)) { n in
        var sum = 0
        for _ in 0..<n { sum &+= chosen(far, .maxUtility) }
        return sum
    }
    registry.add("goals", "choose a goal", variant: ".maxUtility, priorities close: 8 searches", unit: "choice",
                 counters: choice(close, .maxUtility), check: holds(close, .maxUtility, searches: 8)) { n in
        var sum = 0
        for _ in 0..<n { sum &+= chosen(close, .maxUtility) }
        return sum
    }

    // The first row is planning/chain (10 steps)/Boolean again, here as the
    // figure the next two are read against; the two Rich rows are read
    // against each other.
    registry.group("generated actions", "the 10-step chain, with the actions given three ways, and given and built per state on a RichWorldState")
    let chain = Domains.chain(10).flat
    registry.add("generated actions", "chain (10 steps)", variant: "actions: array", unit: "plan") { n in
        var sum = 0
        for _ in 0..<n { sum &+= planner.plan(from: chain.start, goal: chain.goal, actions: chain.actions)?.count ?? -1 }
        return sum
    }
    registry.add("generated actions", "chain (10 steps)", variant: "actionsFor: the same array", unit: "plan", counters: {
        counts(of: planner.search(from: chain.start, goal: chain.goal, actionsFor: { _ in chain.actions }))
    }) { n in
        var sum = 0
        for _ in 0..<n {
            sum &+= planner.plan(from: chain.start, goal: chain.goal, actionsFor: { _ in chain.actions })?.count ?? -1
        }
        return sum
    }
    // The pattern the feature is for: build, per state, only the actions
    // that make sense there. Here that is the one step that can be taken.
    registry.add("generated actions", "chain (10 steps)", variant: "actionsFor: built per state", unit: "plan", counters: {
        counts(of: planner.search(from: chain.start, goal: chain.goal, actionsFor: { state in
            (0..<10).filter { state.get($0) == true && state.get($0 + 1) == false }.map { chain.actions[$0] }
        }))
    }, check: {
        let plan = planner.plan(from: chain.start, goal: chain.goal, actionsFor: { state in
            (0..<10).filter { state.get($0) == true && state.get($0 + 1) == false }.map { chain.actions[$0] }
        })
        return plan?.count == 10 ? nil : "expected 10 steps"
    }) { n in
        var sum = 0
        for _ in 0..<n {
            sum &+= planner.plan(from: chain.start, goal: chain.goal, actionsFor: { state in
                (0..<10).filter { state.get($0) == true && state.get($0 + 1) == false }.map { chain.actions[$0] }
            })?.count ?? -1
        }
        return sum
    }

    // The same on a `RichWorldState`: every expanded state has its actions
    // made for it, conditions and effects included, so what building those
    // costs is in the figure.
    let richChain = Domains.chain(10).rich(Flags11.self)
    let richPlanner = GOAPPlanner<RichWorldState<Flags11>>()
    let keys = (0...10).map { Flags11(rawValue: $0) }
    let names = (0..<10).map { "step\($0)" }
    func stepsBuilt(for state: RichWorldState<Flags11>) -> [Rich<Flags11>] {
        var built: [Rich<Flags11>] = []
        for step in 0..<10 where state.bool(keys[step]) == true && state.bool(keys[step + 1]) == false {
            built.append(Rich(
                name: names[step],
                preconditions: [keys[step]: true, keys[step + 1]: false],
                effects: [keys[step + 1]: true]
            ))
        }
        return built
    }
    // What the search itself costs on this state, with the actions made
    // once: the row below is read against this one.
    registry.add("generated actions", "chain (10 steps)", variant: "actions: array, Rich", unit: "plan") { n in
        var sum = 0
        for _ in 0..<n {
            sum &+= richPlanner.plan(from: richChain.start, goal: richChain.goal, actions: richChain.actions)?.count ?? -1
        }
        return sum
    }
    registry.add("generated actions", "chain (10 steps)", variant: "actionsFor: built per state, Rich", unit: "plan", counters: {
        counts(of: richPlanner.search(from: richChain.start, goal: richChain.goal, actionsFor: stepsBuilt))
    }, check: {
        let report = richPlanner.search(from: richChain.start, goal: richChain.goal, actionsFor: stepsBuilt)
        if report.plan?.count != 10 { return "expected 10 steps" }
        return report.statistics.expandedNodes == 10 ? nil : "expected 10 nodes expanded, got \(report.statistics)"
    }) { n in
        var sum = 0
        for _ in 0..<n {
            sum &+= richPlanner.plan(from: richChain.start, goal: richChain.goal, actionsFor: stepsBuilt)?.count ?? -1
        }
        return sum
    }
}
