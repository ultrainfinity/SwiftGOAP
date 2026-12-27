import SwiftGOAP

// MARK: - Hierarchies and the sub-plan cache

func addHierarchyBenchmarks(to registry: inout Registry) {
    registry.group(
        "hierarchy",
        "planHierarchically over a four-task set with two nested sub-planners; a quarter of the first plans cannot be expanded"
    )

    let planner = GOAPPlanner<BooleanWorldState>()
    let tasks = Squad.tasks
    let goal = Squad.goal
    // Every situation the tasks tell apart, met over and over.
    let members = (0..<Squad.situations).map { Squad.member($0) }
    let mask = Squad.situations - 1
    let recovering = GOAPHierarchyRecovery.replan(maxAttempts: 3)

    func length(_ result: Result<GOAPHierarchicalPlan<Flat>, GOAPHierarchyError>) -> Int {
        (try? result.get().flattened.count) ?? -1
    }
    // Without recovery the members who cannot engage get no plan, and only
    // they; with it everyone gets one, theirs by the dearer route.
    let recoveryMatters: () -> String? = {
        for member in members {
            let plain = planner.planHierarchically(from: member, goal: goal, tasks: tasks)
            let recovered = planner.planHierarchically(from: member, goal: goal, tasks: tasks, recovery: recovering)
            guard let plan = try? recovered.get() else { return "a member has no plan even with recovery" }
            if Squad.canEngage(member) != (length(plain) > 0) { return "a plan failed, or held, where it should not" }
            let names = plan.flattened.actions.map(\.name)
            if names.contains("callSupport") == Squad.canEngage(member) { return "support called by the wrong members" }
        }
        let stranded = members.filter { !Squad.canEngage($0) }.count
        return stranded * 4 == members.count ? nil : "\(stranded) of \(members.count) members cannot engage"
    }

    // Counted over every situation once: the plans the timed loop goes round.
    func tally(_ tasks: [GOAPTask<Flat>], recovery: GOAPHierarchyRecovery) -> () -> [Count] {
        {
            var tally = HierarchyTally()
            for member in members {
                tally.add(planner.planHierarchically(from: member, goal: goal, tasks: tasks, recovery: recovery))
            }
            return tally.counts
        }
    }

    registry.add("hierarchy", "expand the whole tree", variant: "recovery: .none", unit: "plan",
                 counters: tally(tasks, recovery: .none), check: recoveryMatters) { n in
        var sum = 0
        for i in 0..<n {
            sum &+= length(planner.planHierarchically(from: members[i & mask], goal: goal, tasks: tasks))
        }
        return sum
    }
    registry.add("hierarchy", "expand the whole tree", variant: "recovery: .replan(3)", unit: "plan",
                 counters: tally(tasks, recovery: recovering)) { n in
        var sum = 0
        for i in 0..<n {
            sum &+= length(planner.planHierarchically(from: members[i & mask], goal: goal, tasks: tasks, recovery: recovering))
        }
        return sum
    }

    // The same tasks with "engage" costed by what it expands into from the
    // state at hand, not by what it declares: every time the top level
    // weighs it, a hierarchical plan of its own is made to find out.
    let costed: [GOAPTask<Flat>] = tasks.map { task in
        if case .subPlanner(let subPlanner) = task {
            return .subPlanner(subPlanner.withExpandedCost(using: planner))
        }
        return task
    }
    registry.add("hierarchy", "expand the whole tree", variant: "recovery: .replan(3), costs from expansion", unit: "plan",
                 counters: tally(costed, recovery: recovering), check: {
        for member in members {
            let plain = planner.planHierarchically(from: member, goal: goal, tasks: tasks, recovery: recovering)
            let priced = planner.planHierarchically(from: member, goal: goal, tasks: costed, recovery: recovering)
            guard let found = try? priced.get().flattened, let expected = try? plain.get().flattened else {
                return "a member has no plan"
            }
            // Knowing the real costs can only find a plan as cheap or cheaper.
            if found.totalCost > expected.totalCost { return "the plan with real costs is the dearer one" }
        }
        return nil
    }) { n in
        var sum = 0
        for i in 0..<n {
            sum &+= length(planner.planHierarchically(from: members[i & mask], goal: goal, tasks: costed, recovery: recovering))
        }
        return sum
    }

    // The top level alone, with "engage" as one opaque action: the part of a
    // hierarchical plan no cache can take away.
    registry.add("hierarchy", "top level only (no expansion)", unit: "plan", counters: {
        var tally = SearchTally()
        for member in members { tally.add(planner.search(from: member, goal: goal, actions: tasks)) }
        return tally.counts
    }) { n in
        var sum = 0
        for i in 0..<n {
            sum &+= planner.plan(from: members[i & mask], goal: goal, actions: tasks)?.count ?? -1
        }
        return sum
    }

    // What it costs to make the tasks, for whoever makes them more than
    // once: two sub-planners, one inside the other, and nine primitives.
    registry.add("hierarchy", "making the set of tasks (2 sub-planners, 9 primitives)", unit: "set", check: {
        let made = Squad.makeTasks()
        let plan = planner.planHierarchically(from: members[0], goal: goal, tasks: made, recovery: recovering)
        let same = planner.planHierarchically(from: members[0], goal: goal, tasks: tasks, recovery: recovering)
        return length(plan) > 0 && length(plan) == length(same) ? nil : "a set made afresh plans otherwise than the one kept"
    }) { n in
        var sum = 0
        for _ in 0..<n { sum &+= Squad.makeTasks().count }
        return sum
    }

    // The cache. Each iteration plans for a squad member nobody has seen
    // before: the situation recurs, the facts the tasks ignore never do. The
    // caches are created once and stay warm, as they would in a game. Plans
    // are made with recovery, so that every member gets one and the cache
    // is asked for expansions that failed as well as ones that worked.
    registry.group("sub-plan cache", "the same hierarchy with recovery, for a crowd whose members differ in facts the tasks ignore")

    final class Counter {
        var next = 0
    }

    let cachedAgrees: () -> String? = {
        var cache = GOAPSubPlanCache<Flat>(relevantMasks: Squad.masks)
        for index in 0..<2_000 {
            let member = Squad.member(index)
            let cached = planner.planHierarchically(from: member, goal: goal, tasks: tasks, recovery: recovering, cache: &cache)
            let plain = planner.planHierarchically(from: member, goal: goal, tasks: tasks, recovery: recovering)
            guard let found = try? cached.get().flattened, let expected = try? plain.get().flattened else {
                return "member \(index) has no plan"
            }
            if found.actions.map(\.name) != expected.actions.map(\.name) || found.states != expected.states {
                return "the cached plan for member \(index) differs from the uncached one"
            }
        }
        if cache.statistics.rejections != 0 { return "\(cache.statistics.rejections) cached plans did not fit" }
        return cache.statistics.hitRate > 0.8 ? nil : "hit rate \(cache.statistics.hitRate)"
    }

    // Counted on a cache of its own, over the first members of the crowd:
    // the plans made for them, and what the cache was asked on the way.
    func tally(first count: Int, cache: GOAPSubPlanCache<Flat>?) -> () -> [Count] {
        {
            var tally = HierarchyTally()
            guard var cache else {
                for index in 0..<count {
                    tally.add(planner.planHierarchically(from: Squad.member(index), goal: goal, tasks: tasks, recovery: recovering))
                }
                return tally.counts
            }
            for index in 0..<count {
                tally.add(planner.planHierarchically(
                    from: Squad.member(index), goal: goal, tasks: tasks, recovery: recovering, cache: &cache))
            }
            return tally.counts + counts(of: cache.statistics)
        }
    }

    let noCache = Counter()
    registry.add("sub-plan cache", "plan for the next member", variant: "no cache", unit: "plan", repeatable: false,
                 counters: tally(first: 2_000, cache: nil)) { n in
        var sum = 0
        for _ in 0..<n {
            sum &+= length(planner.planHierarchically(
                from: Squad.member(noCache.next), goal: goal, tasks: tasks, recovery: recovering))
            noCache.next &+= 1
        }
        return sum
    }

    final class Cached {
        var cache: GOAPSubPlanCache<Flat>
        var next = 0
        init(_ cache: GOAPSubPlanCache<Flat>) { self.cache = cache }
    }

    // Nothing recurs, so every expansion is a miss and an insertion, and a
    // full cache evicts a quarter of itself at a time, which costs a great
    // deal more than an insertion. A sample has to span several evictions
    // to show what a plan costs on average, so it is long: the one
    // benchmark here whose samples run well past the usual length.
    let wholeState = Cached(GOAPSubPlanCache<Flat>())
    registry.add("sub-plan cache", "plan for the next member", variant: "cache keyed by the whole state", unit: "plan",
                 repeatable: false, minimumIterations: 4096,
                 // Enough members to fill the cache and make it evict.
                 counters: tally(first: 6_000, cache: GOAPSubPlanCache<Flat>())) { n in
        var sum = 0
        for _ in 0..<n {
            sum &+= length(planner.planHierarchically(
                from: Squad.member(wholeState.next), goal: goal, tasks: tasks, recovery: recovering, cache: &wholeState.cache))
            wholeState.next &+= 1
        }
        return sum
    }

    let masked = Cached(GOAPSubPlanCache<Flat>(relevantMasks: Squad.masks))
    registry.add("sub-plan cache", "plan for the next member", variant: "cache keyed by relevant facts", unit: "plan",
                 repeatable: false, counters: tally(first: 2_000, cache: GOAPSubPlanCache<Flat>(relevantMasks: Squad.masks)),
                 check: cachedAgrees) { n in
        var sum = 0
        for _ in 0..<n {
            sum &+= length(planner.planHierarchically(
                from: Squad.member(masked.next), goal: goal, tasks: tasks, recovery: recovering, cache: &masked.cache))
            masked.next &+= 1
        }
        return sum
    }

    // The same on a `RichWorldState`. Building a member is not what is
    // being timed and costs more than planning for one, so the members are
    // made beforehand: every situation thirty-two times over, no two alike
    // in the facts the tasks ignore.
    let richPlanner = GOAPPlanner<RichWorldState<Flags48>>()
    let richMembers = (0..<4096).map { RichSquad.member($0) }
    let richTasks = RichSquad.tasks
    let richGoal = RichSquad.goal
    func richLength(_ result: Result<GOAPHierarchicalPlan<RichSquad.Step>, GOAPHierarchyError>) -> Int {
        (try? result.get().flattened.count) ?? -1
    }
    let richAgrees: () -> String? = {
        var cache = GOAPSubPlanCache<RichSquad.Step>(relevantFacts: RichSquad.relevant)
        for (index, member) in richMembers.prefix(2_000).enumerated() {
            let cached = richPlanner.planHierarchically(from: member, goal: richGoal, tasks: richTasks, recovery: recovering, cache: &cache)
            let plain = richPlanner.planHierarchically(from: member, goal: richGoal, tasks: richTasks, recovery: recovering)
            guard let found = try? cached.get().flattened, let expected = try? plain.get().flattened else {
                return "member \(index) has no plan"
            }
            if found.actions.map(\.name) != expected.actions.map(\.name) || found.states != expected.states {
                return "the cached plan for member \(index) differs from the uncached one"
            }
            // The same steps as the member's boolean twin takes.
            let twin = planner.planHierarchically(from: Squad.member(index), goal: goal, tasks: tasks, recovery: recovering)
            if (try? twin.get().flattened.actions.map(\.name)) != found.actions.map(\.name) {
                return "member \(index) plans differently on the two representations"
            }
        }
        if cache.statistics.rejections != 0 { return "\(cache.statistics.rejections) cached plans did not fit" }
        return cache.statistics.hitRate > 0.8 ? nil : "hit rate \(cache.statistics.hitRate)"
    }

    func richTally(cache: GOAPSubPlanCache<RichSquad.Step>?) -> () -> [Count] {
        {
            var tally = HierarchyTally()
            guard var cache else {
                for member in richMembers.prefix(2_000) {
                    tally.add(richPlanner.planHierarchically(from: member, goal: richGoal, tasks: richTasks, recovery: recovering))
                }
                return tally.counts
            }
            for member in richMembers.prefix(2_000) {
                tally.add(richPlanner.planHierarchically(
                    from: member, goal: richGoal, tasks: richTasks, recovery: recovering, cache: &cache))
            }
            return tally.counts + counts(of: cache.statistics)
        }
    }

    registry.add("sub-plan cache", "plan for the next member", variant: "no cache, Rich", unit: "plan",
                 counters: richTally(cache: nil)) { n in
        var sum = 0
        for i in 0..<n {
            sum &+= richLength(richPlanner.planHierarchically(
                from: richMembers[i & 4095], goal: richGoal, tasks: richTasks, recovery: recovering))
        }
        return sum
    }

    final class RichCached {
        var cache = GOAPSubPlanCache<RichSquad.Step>(relevantFacts: RichSquad.relevant)
        var next = 0
    }
    let richMasked = RichCached()
    registry.add("sub-plan cache", "plan for the next member", variant: "cache keyed by relevant facts, Rich", unit: "plan",
                 repeatable: false,
                 counters: richTally(cache: GOAPSubPlanCache<RichSquad.Step>(relevantFacts: RichSquad.relevant)),
                 check: richAgrees) { n in
        var sum = 0
        for _ in 0..<n {
            sum &+= richLength(richPlanner.planHierarchically(
                from: richMembers[richMasked.next & 4095], goal: richGoal, tasks: richTasks, recovery: recovering,
                cache: &richMasked.cache))
            richMasked.next &+= 1
        }
        return sum
    }
}

// MARK: - Following a plan

func addFollowingBenchmarks(to registry: inout Registry) {
    registry.group("following", "GOAPPlan.resumeIndex and replayed, asked from the middle of a plan")

    /// The two numbers these plans count with.
    enum Counter: Int, RichFact {
        case step, water

        var kind: FactKind { .number }
        static let schema = RichSchema<Counter>()
    }
    typealias Counting = Rich<Counter>

    func plan(of actions: [Counting], from start: RichWorldState<Counter>) -> GOAPPlan<Counting> {
        var states = [start]
        for action in actions { states.append(states[states.count - 1].applying(action.effects)) }
        return GOAPPlan(actions: actions, states: states)
    }

    for length in [10, 50] {
        // Each step needs what the one before it delivers.
        let steps = (0..<length).map {
            Counting(name: "step\($0)", preconditions: [.step: .equals(.integer($0))], effects: [.step: .set(.integer($0 + 1))])
        }
        let chain = plan(of: steps, from: [.step: 0])
        let goal: RichConditions<Counter> = [.step: .equals(.integer(length))]
        let halfway: RichWorldState<Counter> = [.step: .integer(length / 2)]

        registry.add("following", "resumeIndex, dependent steps", variant: "\(length) steps", unit: "call", check: {
            chain.resumeIndex(from: halfway, goal: goal) == length / 2 ? nil : "wrong index"
        }) { n in
            var sum = 0
            for _ in 0..<n { sum &+= chain.resumeIndex(from: halfway, goal: goal) ?? -1 }
            return sum
        }
    }

    for length in [10, 50] {
        // One action repeated: every remainder can run, so every one is
        // replayed to its end. The case the documentation calls quadratic.
        let drink = Counting(name: "drink", preconditions: [:], effects: [.water: .add(1)])
        let drinks = plan(of: Array(repeating: drink, count: length), from: [.water: 0])
        let goal: RichConditions<Counter> = [.water: .atLeast(Double(length))]
        let halfway: RichWorldState<Counter> = [.water: .integer(length / 2)]

        registry.add("following", "resumeIndex, one action repeated", variant: "\(length) steps", unit: "call", check: {
            drinks.resumeIndex(from: halfway, goal: goal) == length / 2 ? nil : "wrong index"
        }) { n in
            var sum = 0
            for _ in 0..<n { sum &+= drinks.resumeIndex(from: halfway, goal: goal) ?? -1 }
            return sum
        }
    }

    let chain = Domains.chain(10).flat
    let found = GOAPPlanner<BooleanWorldState>().plan(from: chain.start, goal: chain.goal, actions: chain.actions)!
    let middle = found.states[5]
    registry.add("following", "replayed (5 steps left of 10)", variant: "Boolean", unit: "call") { n in
        var sum = 0
        for _ in 0..<n { sum &+= found.replayed(from: middle, startingAt: 5)?.count ?? -1 }
        return sum
    }
}

// MARK: - The agent

func addAgentBenchmarks(to registry: inout Registry) {
    registry.group("agent", "GOAPAgent.update, and a whole errand from first update to goal")

    // A guard: stay fed, patrol, with a chain of ten steps to walk for the
    // patrol. Facts: 0…10 the patrol's waypoints, 11=fed, 12=hasFood,
    // 20=something nobody asks about.
    let patrolSteps = Domains.chain(10).flat.actions
    let eat = Flat(name: "eat", preconditions: .facts([(11, false), (12, true)]), effects: .facts([(11, true)]))
    let actions = patrolSteps + [eat]
    let patrol = GOAPGoal<BooleanWorldState>(name: "patrol", conditions: .facts([(10, true)]), priority: 1)
    let stayFed = GOAPGoal<BooleanWorldState>(name: "stayFed", conditions: .facts([(11, true)]), priority: 10)

    func world(tick: Bool = false, fed: Bool = true, food: Bool = false) -> BooleanWorldState {
        BooleanWorldState.facts(
            (0...10).map { ($0, $0 == 0) } + [(11, fed), (12, food), (20, tick)]
        )
    }

    final class Holder {
        var agent: GOAPAgent<Flat>
        var flip = false
        init(_ agent: GOAPAgent<Flat>) { self.agent = agent }
    }

    func running(_ agent: GOAPAgent<Flat>) -> Holder {
        let holder = Holder(agent)
        holder.agent.update(observing: world())
        return holder
    }
    let isRunning: (Holder) -> () -> String? = { holder in
        { holder.agent.status == .running ? nil : "the agent is \(holder.agent.status), not running" }
    }

    /// What a new agent does over a thousand updates, shown `worlds` in
    /// turn after a first look at `first`: how often it searched, and how
    /// many of those updates left it with an action. The counted agent is
    /// made here, so the ones the benchmarks keep warm are left as they are.
    func watched<Action: GOAPAction>(
        _ agent: GOAPAgent<Action>, first: Action.State, then worlds: [Action.State]
    ) -> () -> [Count] {
        {
            var agent = agent
            agent.update(observing: first)
            var busy = 0
            for turn in 0..<1_000 where agent.update(observing: worlds[turn % worlds.count]).current != nil { busy += 1 }
            return [Count("updates", 1_001), Count("searches", agent.diagnostics.searchCount), Count("updatesWithAnAction", busy)]
        }
    }

    // Nothing moves: what an update costs when there is nothing to decide.
    let steady = running(GOAPAgent(goals: [stayFed, patrol], actions: actions))
    let still = world()
    registry.add("agent", "update, world unchanged", variant: "plan running", unit: "update",
                 counters: watched(GOAPAgent(goals: [stayFed, patrol], actions: actions), first: world(), then: [still]),
                 check: isRunning(steady)) { n in
        var sum = 0
        for _ in 0..<n { sum &+= steady.agent.update(observing: still).current == nil ? 0 : 1 }
        return sum
    }

    let hungry = world(fed: false)
    let stuck = Holder(GOAPAgent(goals: [stayFed], actions: [eat]))
    stuck.agent.update(observing: hungry)
    registry.add("agent", "update, world unchanged", variant: "stuck", unit: "update",
                 counters: watched(GOAPAgent(goals: [stayFed], actions: [eat]), first: hungry, then: [hungry]), check: {
        stuck.agent.status == .stuck ? nil : "the agent is \(stuck.agent.status), not stuck"
    }) { n in
        var sum = 0
        for _ in 0..<n { sum &+= stuck.agent.update(observing: hungry).current == nil ? 0 : 1 }
        return sum
    }

    // The same patrol over a RichWorldState: what the agent's own
    // bookkeeping — comparing what it is shown with what it saw last,
    // checking the plan still fits — costs on the dearer kind of state.
    let richChain = Domains.chain(10).rich(Flags11.self)
    let richPatrol = GOAPGoal<RichWorldState<Flags11>>(name: "patrol", conditions: richChain.goal, priority: 1)
    final class RichHolder {
        var agent: GOAPAgent<Rich<Flags11>>
        init(_ agent: GOAPAgent<Rich<Flags11>>) { self.agent = agent }
    }
    let richSteady = RichHolder(GOAPAgent(goals: [richPatrol], actions: richChain.actions))
    richSteady.agent.update(observing: richChain.start)
    // Equal to what the agent saw, but not the same storage: the comparison
    // has to look at the contents, as it would with a fresh observation.
    let richStill = Domains.chain(10).rich(Flags11.self).start
    registry.add("agent", "update, world unchanged", variant: "plan running, Rich state", unit: "update",
                 counters: watched(GOAPAgent(goals: [richPatrol], actions: richChain.actions), first: richChain.start, then: [richStill]),
                 check: {
        richSteady.agent.status == .running ? nil : "the agent is \(richSteady.agent.status), not running"
    }) { n in
        var sum = 0
        for _ in 0..<n { sum &+= richSteady.agent.update(observing: richStill).current == nil ? 0 : 1 }
        return sum
    }

    // A fact no goal or action mentions flips on every update: the agent
    // has to look again each time, and finds nothing to change.
    let even = world(tick: false)
    let odd = world(tick: true)
    let ticking = running(GOAPAgent(goals: [stayFed, patrol], actions: actions))
    registry.add("agent", "update, unrelated fact changing", variant: "nothing else to do", unit: "update",
                 counters: watched(GOAPAgent(goals: [stayFed, patrol], actions: actions), first: world(), then: [odd, even]),
                 check: isRunning(ticking)) { n in
        var sum = 0
        for _ in 0..<n {
            ticking.flip.toggle()
            sum &+= ticking.agent.update(observing: ticking.flip ? odd : even).current == nil ? 0 : 1
        }
        return sum
    }

    // The same, with a more important goal that has no plan (the guard is
    // hungry and has no food). With the default policy that goal is searched
    // for again on every change; a retry interval puts most of those off.
    let hungryEven = world(tick: false, fed: false)
    let hungryOdd = world(tick: true, fed: false)
    func hungryAgent(_ policy: GOAPAgentPolicy) -> Holder {
        let holder = Holder(GOAPAgent(goals: [stayFed, patrol], actions: actions, policy: policy))
        holder.agent.update(observing: hungryEven)
        return holder
    }
    let eager = hungryAgent(GOAPAgentPolicy())
    func hungryWatched(_ policy: GOAPAgentPolicy) -> () -> [Count] {
        watched(
            GOAPAgent(goals: [stayFed, patrol], actions: actions, policy: policy),
            first: hungryEven, then: [hungryOdd, hungryEven]
        )
    }
    registry.add("agent", "update, unrelated fact changing", variant: "a goal has no plan, retry 1",
                 unit: "update", counters: hungryWatched(GOAPAgentPolicy()), check: isRunning(eager)) { n in
        var sum = 0
        for _ in 0..<n {
            eager.flip.toggle()
            sum &+= eager.agent.update(observing: eager.flip ? hungryOdd : hungryEven).current == nil ? 0 : 1
        }
        return sum
    }
    let patient = hungryAgent(GOAPAgentPolicy(retryInterval: 60))
    registry.add("agent", "update, unrelated fact changing", variant: "a goal has no plan, retry 60",
                 unit: "update", counters: hungryWatched(GOAPAgentPolicy(retryInterval: 60)), check: isRunning(patient)) { n in
        var sum = 0
        for _ in 0..<n {
            patient.flip.toggle()
            sum &+= patient.agent.update(observing: patient.flip ? hungryOdd : hungryEven).current == nil ? 0 : 1
        }
        return sum
    }

    // An errand from nothing to done: a new agent, one search, ten actions
    // carried out by a world that does what it is told.
    func errand<State: WorldState>(_ goal: GOAPGoal<State>, _ actions: [BasicAction<State>], from start: State) -> Int {
        var agent = GOAPAgent(goals: [goal], actions: actions)
        var state = start
        var steps = 0
        for _ in 0..<40 {
            guard let action = agent.update(observing: state).current else { break }
            state = state.applying(action.effects)
            steps += 1
        }
        return agent.status == .idle && agent.diagnostics.searchCount == 1 ? steps : -1
    }
    /// The same errand, counted: the actions carried out and the searches
    /// it took to find them.
    func errandCounts<State: WorldState>(
        _ goal: GOAPGoal<State>, _ actions: [BasicAction<State>], from start: State
    ) -> () -> [Count] {
        {
            var agent = GOAPAgent(goals: [goal], actions: actions)
            var state = start
            var steps = 0
            for _ in 0..<40 {
                guard let action = agent.update(observing: state).current else { break }
                state = state.applying(action.effects)
                steps += 1
            }
            return [Count("actions", steps), Count("searches", agent.diagnostics.searchCount)]
        }
    }
    let errandStart = world()
    registry.add("agent", "errand (10 actions to the goal)", variant: "Boolean", unit: "errand",
                 counters: errandCounts(patrol, patrolSteps, from: errandStart), check: {
        let steps = errand(patrol, patrolSteps, from: errandStart)
        return steps == 10 ? nil : "the errand took \(steps) steps, or more than one search"
    }) { n in
        var sum = 0
        for _ in 0..<n { sum &+= errand(patrol, patrolSteps, from: errandStart) }
        return sum
    }
    registry.add("agent", "errand (10 actions to the goal)", variant: "Rich", unit: "errand",
                 counters: errandCounts(richPatrol, richChain.actions, from: richChain.start), check: {
        let steps = errand(richPatrol, richChain.actions, from: richChain.start)
        return steps == 10 ? nil : "the errand took \(steps) steps, or more than one search"
    }) { n in
        var sum = 0
        for _ in 0..<n { sum &+= errand(richPatrol, richChain.actions, from: richChain.start) }
        return sum
    }

    // Eight goals whose priorities are set anew on every update, chosen by
    // utility: the plans are found once and re-scored after that.
    let reach = (0..<8).map {
        Flat(name: "reach\($0)", cost: 2, preconditions: .facts([($0, false)]), effects: .facts([($0, true)]))
    }
    func goals(favourite: Int) -> [GOAPGoal<BooleanWorldState>] {
        (0..<8).map {
            GOAPGoal(name: "goal\($0)", conditions: .facts([($0, true)]), priority: $0 == favourite ? 100 : 10 + $0)
        }
    }
    let goalSets = (0..<8).map { goals(favourite: $0) }
    let nothingDone = BooleanWorldState.facts((0..<8).map { ($0, false) })
    final class Chooser {
        var agent: GOAPAgent<Flat>
        var turn = 0
        init(_ agent: GOAPAgent<Flat>) { self.agent = agent }
    }
    let chooser = Chooser(GOAPAgent(goals: goalSets[0], actions: reach, strategy: .maxUtility))
    chooser.agent.update(observing: nothingDone)
    registry.add("agent", "setGoals, then update (8 goals)", variant: "priorities moved", unit: "update", counters: {
        var probe = GOAPAgent(goals: goalSets[0], actions: reach, strategy: .maxUtility)
        probe.update(observing: nothingDone)
        var favouriteChosen = 0
        for turn in 1...1_000 {
            probe.setGoals(goalSets[turn & 7])
            if probe.update(observing: nothingDone).goal?.name == "goal\(turn & 7)" { favouriteChosen += 1 }
        }
        return [Count("updates", 1_001), Count("searches", probe.diagnostics.searchCount), Count("favouriteChosen", favouriteChosen)]
    }, check: {
        var probe = GOAPAgent(goals: goalSets[0], actions: reach, strategy: .maxUtility)
        probe.update(observing: nothingDone)
        let searches = probe.diagnostics.searchCount
        for turn in 1..<24 {
            probe.setGoals(goalSets[turn & 7])
            if probe.update(observing: nothingDone).goal?.name != "goal\(turn & 7)" { return "the favourite goal was not chosen" }
        }
        // The point of the benchmark: plans are found once and re-scored.
        return probe.diagnostics.searchCount == searches ? nil : "the agent searched again after the first update"
    }) { n in
        var sum = 0
        for _ in 0..<n {
            chooser.turn = (chooser.turn + 1) & 7
            chooser.agent.setGoals(goalSets[chooser.turn])
            sum &+= chooser.agent.update(observing: nothingDone).goal?.priority ?? -1
        }
        return sum
    }
}

// MARK: - A crowd

/// A crowd of guards on patrol, each a `GOAPAgent` with a world of its own,
/// moved forward a frame at a time: every guard is shown its world and
/// updated, as a game does once a frame.
///
/// A guard walks ten waypoints. One frame in four its step is done and the
/// world says so; one frame in four something it has no use for changes;
/// the other two nothing does. A finished patrol starts again, which is the
/// only thing a guard searches for: one search in forty frames. The guards
/// start at different points of that cycle, and the crowd is run in for a
/// few frames when it is made — every guard's first update is a search,
/// which no later frame is like — so every frame it is timed on holds the
/// same mix of work and costs the same whenever it is taken.
final class Crowd {
    /// Facts 0…10 are the waypoints; 11 is "fed"; 20 is the thing nobody
    /// has a use for.
    private static let steps = Domains.chain(10).flat.actions
    private static let goals = [
        GOAPGoal<BooleanWorldState>(name: "stayFed", conditions: .facts([(11, true)]), priority: 10),
        GOAPGoal<BooleanWorldState>(name: "patrol", conditions: .facts([(10, true)]), priority: 1),
    ]
    private static let actions = steps + [
        Flat(name: "eat", preconditions: .facts([(11, false), (12, true)]), effects: .facts([(11, true)])),
    ]

    /// A guard who has reached waypoint `reached`.
    private static func world(reached: Int) -> BooleanWorldState {
        .facts((0...10).map { ($0, $0 <= reached) } + [(11, true), (12, false), (20, false)])
    }

    private var agents: [GOAPAgent<Flat>]
    private var worlds: [BooleanWorldState]
    private(set) var frame = 0
    private(set) var patrolsFinished = 0

    init(size: Int) {
        agents = (0..<size).map { _ in GOAPAgent(goals: Crowd.goals, actions: Crowd.actions) }
        // Guard `i` is `i % 40` frames into the forty of a patrol.
        worlds = (0..<size).map { Crowd.world(reached: ($0 % 40) / 4) }
        for _ in 0..<Crowd.runIn { _ = step() }
    }

    /// Frames taken before the crowd is handed over: the first, in which
    /// everybody plans, and enough more for the first patrols to end.
    static let runIn = 8

    var size: Int { agents.count }
    var searches: Int { agents.reduce(0) { $0 + $1.diagnostics.searchCount } }
    var stuck: Int { agents.filter { $0.status == .stuck }.count }

    /// One frame. Returns how many guards have an action to carry on with.
    func step() -> Int {
        var busy = 0
        for index in agents.indices {
            switch (frame + index) % 4 {
            case 0:
                if let action = agents[index].currentAction {
                    worlds[index] = worlds[index].applying(action.effects)
                }
            case 2:
                let heard = worlds[index].get(20) == true
                worlds[index].set(20, to: !heard)
            default:
                break
            }
            let update = agents[index].update(observing: worlds[index])
            if update.current != nil {
                busy += 1
            } else if update.status == .idle {
                // Round again from the first waypoint.
                patrolsFinished += 1
                worlds[index] = Crowd.world(reached: 0)
            }
        }
        frame += 1
        return busy
    }
}

func addCrowdBenchmarks(to registry: inout Registry) {
    registry.group(
        "crowd",
        "one frame for a crowd of patrolling GOAPAgents over BooleanWorldState: every agent shown its world and updated"
    )

    // The scenario is the same at every size, so it is checked once, on a
    // crowd small enough to run for many frames in a debug build.
    let behaves: () -> String? = {
        let crowd = Crowd(size: 80)
        // Frame by frame, the searches made: after the run-in every frame
        // has to hold the same few, or a sample depends on where it starts.
        var perFrame: [Int] = []
        var before = crowd.searches
        for _ in 0..<(400 - Crowd.runIn) {
            _ = crowd.step()
            perFrame.append(crowd.searches - before)
            before = crowd.searches
        }
        if let most = perFrame.max(), let fewest = perFrame.min(), most - fewest > 2 {
            return "between \(fewest) and \(most) searches a frame; the frames are not alike"
        }
        if crowd.stuck > 0 { return "\(crowd.stuck) guards are stuck" }
        // Ten patrols of forty frames each, give or take the one under way.
        let expected = crowd.size * 400 / 40
        if abs(crowd.patrolsFinished - expected) > crowd.size {
            return "\(crowd.patrolsFinished) patrols finished, about \(expected) expected"
        }
        // One search a patrol, and nothing else is ever searched for.
        let searches = crowd.searches
        if searches < crowd.patrolsFinished || searches > crowd.patrolsFinished + crowd.size {
            return "\(searches) searches for \(crowd.patrolsFinished) patrols"
        }
        return nil
    }

    for (position, size) in [100, 500, 2000].enumerated() {
        let crowd = Crowd(size: size)
        registry.add("crowd", "one frame, every agent updated", variant: "\(size) agents", unit: "frame",
                     repeatable: false, counters: {
            // A crowd of its own, three patrols long. The searches include
            // the run-in, in which every guard plans once.
            let counted = Crowd(size: size)
            var busy = 0
            for _ in 0..<120 { busy += counted.step() }
            return [
                Count("frames", Crowd.runIn + 120), Count("searches", counted.searches),
                Count("patrolsFinished", counted.patrolsFinished), Count("stuck", counted.stuck),
                Count("updatesWithAnAction", busy),
            ]
        }, check: position == 0 ? behaves : { nil }) { n in
            var sum = 0
            for _ in 0..<n { sum &+= crowd.step() }
            return sum
        }
    }
}
