import Foundation
import SwiftGOAP

// MARK: - Waiting for a scheduler from a thread that can

/// Runs `work` and holds the calling thread until it is done. A benchmark
/// is timed on one thread from start to finish; a game would do its waiting
/// in a task and go on with the frame.
func blocking<Value: Sendable>(_ work: @escaping @Sendable () async -> Value) -> Value {
    let box = BlockingResult<Value>()
    let done = DispatchSemaphore(value: 0)
    Task.detached(priority: .high) {
        box.value = await work()
        done.signal()
    }
    done.wait()
    return box.value!
}

/// Where `blocking` puts what the work returned: written once, by the task,
/// before the thread that reads it is let go.
final class BlockingResult<Value>: @unchecked Sendable {
    var value: Value?
}

/// Workers for the benchmarks' schedulers: three, or fewer on a machine
/// that has not the cores for them.
let benchmarkWorkers = max(1, min(3, ProcessInfo.processInfo.activeProcessorCount - 1))

// MARK: - A crowd whose searches take some finding

/// The guards of `Crowd` again — ten waypoints, a step done one frame in
/// four, something of no use to them changing one frame in four — with
/// seven things to look at on the way. Looking leads nowhere, and the
/// planner has to find that out: a patrol's plan is the same ten steps,
/// found among some eight hundred states where `Crowd`'s is found among
/// eleven. That is a search worth taking off the thread that runs the game.
///
/// The crowd is run either way: every guard searching for itself in its
/// update, or updated without searching and sent to a scheduler when that
/// leaves a search undone.
final class WatchCrowd {
    static let distractions = 7
    private static let goals = [
        GOAPGoal<BooleanWorldState>(name: "stayFed", conditions: .facts([(11, true)]), priority: 10),
        GOAPGoal<BooleanWorldState>(name: "patrol", conditions: .facts([(10, true)]), priority: 1),
    ]
    private static let actions: [Flat] = Domains.chain(10).flat.actions + [
        Flat(name: "eat", preconditions: .facts([(11, false), (12, true)]), effects: .facts([(11, true)])),
    ] + (0..<distractions).map {
        Flat(name: "look\($0)", preconditions: .facts([(30 + $0, false)]), effects: .facts([(30 + $0, true)]))
    }

    /// A guard who has reached waypoint `reached`, having looked at nothing.
    private static func world(reached: Int) -> BooleanWorldState {
        .facts(
            (0...10).map { ($0, $0 <= reached) } + [(11, true), (12, false), (20, false)]
                + (0..<distractions).map { (30 + $0, false) }
        )
    }

    /// The states one search for a patrol expands.
    static var expansionsOfAPatrol: Int {
        GOAPPlanner<BooleanWorldState>()
            .search(from: world(reached: 0), goal: goals[1].conditions, actions: actions)
            .statistics.expandedNodes
    }

    private var agents: [GOAPAgent<Flat>]
    private var worlds: [BooleanWorldState]
    /// Guards sent to the scheduler and not yet back.
    private var away: [Bool]
    private let scheduler: GOAPPlanScheduler<Int, GOAPAgentTurn<Flat>>?
    private(set) var frame = 0
    private(set) var patrolsFinished = 0
    private(set) var sent = 0
    private(set) var busy = 0

    /// Whether the time spent waiting for answers is left out of the sample
    /// a frame is timed in: what is timed is then what the frame's own
    /// thread does, and no more.
    var waitsOffTheClock = false

    /// - Parameter scheduled: Whether searches go to a scheduler.
    init(size: Int, scheduled: Bool) {
        agents = (0..<size).map { _ in GOAPAgent(goals: WatchCrowd.goals, actions: WatchCrowd.actions) }
        worlds = (0..<size).map { WatchCrowd.world(reached: ($0 % 40) / 4) }
        away = Array(repeating: false, count: size)
        // The suite's own thread asks for the fast cores (see main.swift);
        // the workers ask for the same, so that the two are timed alike.
        scheduler = scheduled
            ? GOAPPlanScheduler(maxConcurrentSearches: benchmarkWorkers, taskPriority: .userInitiated) : nil
        for _ in 0..<Crowd.runIn { _ = step(waitingForAnswers: true) }
    }

    var size: Int { agents.count }
    var searches: Int { agents.reduce(0) { $0 + $1.diagnostics.searchCount } }
    var stuck: Int { zip(agents, away).filter { !$1 && $0.status == .stuck }.count }
    var awayNow: Int { away.filter { $0 }.count }

    private func note(_ update: GOAPAgentUpdate<Flat>, for index: Int) {
        if update.current != nil {
            busy += 1
        } else if update.status == .idle {
            // Round again from the first waypoint.
            patrolsFinished += 1
            worlds[index] = WatchCrowd.world(reached: 0)
        }
    }

    /// One frame. Returns how many guards had an action to carry on with.
    ///
    /// - Parameter waitingForAnswers: With a scheduler, whether the frame
    ///   waits for everything it sent to come back, which makes every frame
    ///   the same whatever the threads do. Without, it collects what has
    ///   come and goes on, as a game does.
    func step(waitingForAnswers: Bool) -> Int {
        let before = busy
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
            if away[index] { continue }
            guard let scheduler else {
                note(agents[index].update(observing: worlds[index]), for: index)
                continue
            }
            let update = agents[index].update(observing: worlds[index], searching: false)
            if agents[index].hasUnansweredSearches {
                scheduler.submitUpdate(for: index, of: agents[index], observing: worlds[index])
                away[index] = true
                sent += 1
            } else {
                note(update, for: index)
            }
        }
        if let scheduler {
            let collect = {
                blocking {
                    if waitingForAnswers { await scheduler.waitUntilIdle() }
                    return await scheduler.drainCompleted()
                }
            }
            let answers = waitsOffTheClock ? offTheClock(collect) : collect()
            for answer in answers {
                agents[answer.id] = answer.output.agent
                away[answer.id] = false
                note(answer.output.update, for: answer.id)
            }
        }
        frame += 1
        return busy - before
    }

    /// Waits for whoever is away.
    func gather() {
        guard let scheduler, away.contains(true) else { return }
        let answers = blocking {
            await scheduler.waitUntilIdle()
            return await scheduler.drainCompleted()
        }
        for answer in answers {
            agents[answer.id] = answer.output.agent
            away[answer.id] = false
            note(answer.output.update, for: answer.id)
        }
    }
}

// MARK: - One list of actions, read by several threads

/// `searches` searches of `problem` on each of `tasks` tasks at once, every
/// one of them over the same array of actions: what several workers do when
/// they plan for agents of one kind. Returns the lengths of the plans,
/// added up, with -1 for a search that found none.
func plansAtOnce<Action: GOAPAction>(
    _ problem: Problem<Action>, planner: GOAPPlanner<Action.State>, tasks: Int, searches: Int, unshared: Bool = false
) -> Int {
    blocking {
        await withTaskGroup(of: Int.self) { group in
            for _ in 0..<tasks {
                group.addTask(priority: .userInitiated) {
                    let start = unshared ? problem.start.unshared() : problem.start
                    var sum = 0
                    for _ in 0..<searches {
                        sum &+= planner.plan(from: start, goal: problem.goal, actions: problem.actions)?.count ?? -1
                    }
                    return sum
                }
            }
            var total = 0
            for await sum in group { total &+= sum }
            return total
        }
    }
}

/// The search of `Domains.exhaustive` — 1024 states expanded to find that
/// there is no plan, a handful of actions offered in each — run on one, two
/// and four tasks at once over one array of actions. Few actions a state
/// is where sharing shows: whatever a search does once for every state it
/// expands is then a large part of what the state costs.
func addSharedListBenchmarks(to registry: inout Registry) {
    registry.group(
        "threads",
        "the same search on several tasks at once, all reading one array of actions: what each search then takes"
    )
    let flat = Domains.exhaustive.flat
    let rich = Domains.exhaustive.rich(Flags11.self)
    let flatPlanner = GOAPPlanner<BooleanWorldState>(checksReachability: false)
    let richPlanner = GOAPPlanner<RichWorldState<Flags11>>(checksReachability: false)
    for tasks in [1, 2, 4] {
        let variant = tasks == 1 ? "1 task" : "\(tasks) tasks at once"
        registry.add("threads", "1024 states searched over a shared list, Boolean", variant: variant, unit: "search each",
                     minimumIterations: 16, check: {
            let found = plansAtOnce(flat, planner: flatPlanner, tasks: tasks, searches: 3)
            return found == -3 * tasks ? nil : "a plan was found where there is none"
        }) { n in plansAtOnce(flat, planner: flatPlanner, tasks: tasks, searches: n) }
    }
    for tasks in [1, 2, 4] {
        let variant = tasks == 1 ? "1 task" : "\(tasks) tasks at once"
        registry.add("threads", "1024 states searched over a shared list, Rich", variant: variant, unit: "search each",
                     minimumIterations: 16, check: {
            let found = plansAtOnce(rich, planner: richPlanner, tasks: tasks, searches: 3)
            return found == -3 * tasks ? nil : "a plan was found where there is none"
        }) { n in plansAtOnce(rich, planner: richPlanner, tasks: tasks, searches: n) }
    }

    // Numbers are another thing searches can share. A `RichWorldState`
    // keeps them in storage its copies share until one writes a number,
    // and here every task starts from a copy of one state: the trader's
    // errand, whose chores change flags and leave the numbers alone.
    let trade = Problem<Trade.Step>(start: Trade.start, goal: Trade.goal, actions: Trade.actions)
    let tradePlanner = GOAPPlanner<RichWorldState<Trade.Fact>>()
    for tasks in [1, 2, 4] {
        let variant = tasks == 1 ? "1 task" : "\(tasks) tasks at once"
        registry.add("threads", "trade, planned from copies of one state with numbers", variant: variant, unit: "plan each",
                     minimumIterations: 16, check: {
            let steps = plansAtOnce(trade, planner: tradePlanner, tasks: tasks, searches: 3)
            return steps == Trade.planLength * 3 * tasks ? nil : "\(steps) steps where \(Trade.planLength * 3 * tasks) were planned"
        }) { n in plansAtOnce(trade, planner: tradePlanner, tasks: tasks, searches: n) }
    }
    // And what `unshared()` is for: each task asks for the state unshared
    // once, and plans from that.
    registry.add("threads", "trade, planned from copies of one state with numbers",
                 variant: "4 tasks at once, each from the state unshared", unit: "plan each", minimumIterations: 16, check: {
        let steps = plansAtOnce(trade, planner: tradePlanner, tasks: 4, searches: 3, unshared: true)
        return steps == Trade.planLength * 12 ? nil : "\(steps) steps where \(Trade.planLength * 12) were planned"
    }) { n in plansAtOnce(trade, planner: tradePlanner, tasks: 4, searches: n, unshared: true) }

    // The same errand asked of a scheduler, every request from a copy of
    // the one state: how often an answer comes when the workers are all
    // at it — the time for every answer, divided by how many there were.
    let errands = GOAPPlanScheduler<Int, GOAPSearchReport<Trade.Step>>(maxConcurrentSearches: benchmarkWorkers)
    let stepsPlanned: @Sendable (Int) -> Int = { requests in
        for id in 0..<requests {
            errands.submitSearch(for: id, from: Trade.start, goal: Trade.goal, actions: Trade.actions, planner: tradePlanner)
        }
        let answers = blocking {
            await errands.waitUntilIdle()
            return await errands.drainCompleted()
        }
        var steps = 0
        for answer in answers { steps &+= answer.output.plan?.count ?? -1 }
        return steps
    }
    registry.add("threads", "trade, searched for by a scheduler from copies of one state with numbers",
                 variant: "\(benchmarkWorkers) workers", unit: "search", minimumIterations: 64, check: {
        let steps = stepsPlanned(48)
        return steps == Trade.planLength * 48 ? nil : "\(steps) steps where \(Trade.planLength * 48) were planned"
    }) { n in stepsPlanned(n) }

    // Hierarchies. The squad's tasks are one set, and the sub-planners in
    // it — their names, their children, the closures they are made of —
    // are the same for every task that plans with them, on whatever
    // thread. Planned with recovery, so that every member gets a plan.
    let squadPlanner = GOAPPlanner<BooleanWorldState>()
    let squadTasks = Squad.tasks
    let squad = (0..<Squad.situations).map { Squad.member($0) }
    let recovering = GOAPHierarchyRecovery.replan(maxAttempts: 3)
    @Sendable func length(_ result: Result<GOAPHierarchicalPlan<Flat>, GOAPHierarchyError>) -> Int {
        (try? result.get().flattened.count) ?? -1
    }
    // What every member's plan adds up to, planned one after another, and
    // whether every member has one.
    let lengths = squad.map {
        length(squadPlanner.planHierarchically(from: $0, goal: Squad.goal, tasks: squadTasks, recovery: recovering))
    }
    let stepsOfTheSquad = lengths.reduce(0, +)
    let everyMemberHasAPlan = lengths.allSatisfy { $0 > 0 }
    // The caches outlive a sample and stay warm, as they would in a game:
    // one for each task, which nobody else touches.
    final class Caches: @unchecked Sendable {
        var each: [GOAPSubPlanCache<Flat>]
        init(count: Int) { each = (0..<count).map { _ in GOAPSubPlanCache<Flat>(relevantMasks: Squad.masks) } }
    }
    func hierarchiesAtOnce(tasks: Int, plans: Int, caches: Caches?) -> Int {
        blocking {
            await withTaskGroup(of: (Int, Int, GOAPSubPlanCache<Flat>?).self) { group in
                for task in 0..<tasks {
                    let own = caches?.each[task]
                    group.addTask(priority: .userInitiated) {
                        var sum = 0
                        guard var cache = own else {
                            for index in 0..<plans {
                                sum &+= length(squadPlanner.planHierarchically(
                                    from: squad[index & (Squad.situations - 1)], goal: Squad.goal, tasks: squadTasks,
                                    recovery: recovering))
                            }
                            return (task, sum, nil)
                        }
                        for index in 0..<plans {
                            sum &+= length(squadPlanner.planHierarchically(
                                from: squad[index & (Squad.situations - 1)], goal: Squad.goal, tasks: squadTasks,
                                recovery: recovering, cache: &cache))
                        }
                        return (task, sum, cache)
                    }
                }
                var total = 0
                for await (task, sum, cache) in group {
                    total &+= sum
                    if let cache { caches?.each[task] = cache }
                }
                return total
            }
        }
    }
    for (name, cached) in [("squad hierarchy, planned over one set of tasks", false),
                           ("squad hierarchy over one set of tasks, a cache for each task", true)] {
        for tasks in [1, 2, 4] {
            let caches = cached ? Caches(count: tasks) : nil
            let variant = tasks == 1 ? "1 task" : "\(tasks) tasks at once"
            registry.add("threads", name, variant: variant, unit: "plan each", minimumIterations: 128, check: {
                let steps = hierarchiesAtOnce(tasks: tasks, plans: Squad.situations, caches: caches)
                if !everyMemberHasAPlan { return "a member of the squad has no plan" }
                return steps == stepsOfTheSquad * tasks ? nil : "\(steps) steps where \(stepsOfTheSquad * tasks) were planned"
            }) { n in hierarchiesAtOnce(tasks: tasks, plans: n, caches: caches) }
        }
    }
}

func addSchedulerBenchmarks(to registry: inout Registry) {
    registry.group(
        "scheduler",
        "GOAPPlanScheduler on \(benchmarkWorkers) workers: what a request costs, and a crowd whose searches are sent to it"
    )

    // What it costs to ask for something and get it back, when the work
    // itself is nothing: the least a request can take, and what a search
    // has to be dearer than to be worth sending.
    do {
        let scheduler = GOAPPlanScheduler<Int, Int>(maxConcurrentSearches: benchmarkWorkers)
        registry.add("scheduler", "a request, from asking to the answer", variant: "work that takes no time",
                     unit: "request", minimumIterations: 256, counters: {
            let counted = GOAPPlanScheduler<Int, Int>(maxConcurrentSearches: benchmarkWorkers)
            for id in 0..<1_000 { counted.submit(for: id % 400, revision: id) { id } }
            let (answers, statistics) = blocking {
                await counted.waitUntilIdle()
                let answers = await counted.drainCompleted()
                return (answers, await counted.statistics())
            }
            return [
                Count("submitted", statistics.submitted), Count("delivered", statistics.delivered),
                Count("givenUp", statistics.superseded + statistics.cancelled),
                Count("answersToTheLatestRequest", answers.filter { $0.revision >= 600 && $0.output == $0.revision }.count),
            ]
        }, check: {
            let checked = GOAPPlanScheduler<Int, Int>(maxConcurrentSearches: benchmarkWorkers)
            for id in 0..<500 { checked.submit(for: id) { id &* 3 } }
            let answers = blocking {
                await checked.waitUntilIdle()
                return await checked.drainCompleted()
            }
            if answers.count != 500 { return "\(answers.count) answers to 500 requests" }
            if answers.contains(where: { $0.output != $0.id &* 3 }) { return "an answer is not its request's" }
            return nil
        }) { n in
            for id in 0..<n { scheduler.submit(for: id) { id } }
            let answers = blocking {
                await scheduler.waitUntilIdle()
                return await scheduler.drainCompleted()
            }
            return answers.count
        }
    }

    // The scenario, checked once on a crowd small enough for a debug build:
    // sent to a scheduler and waited for, the guards do frame for frame
    // what they do searching for themselves.
    let behaves: () -> String? = {
        let home = WatchCrowd(size: 80, scheduled: false)
        let sentOut = WatchCrowd(size: 80, scheduled: true)
        for frame in 0..<200 {
            let expected = home.step(waitingForAnswers: true)
            let got = sentOut.step(waitingForAnswers: true)
            if expected != got { return "frame \(frame): \(got) guards busy through the scheduler, \(expected) at home" }
        }
        if home.stuck > 0 || sentOut.stuck > 0 { return "guards are stuck" }
        if home.patrolsFinished != sentOut.patrolsFinished || home.searches != sentOut.searches {
            return "\(sentOut.patrolsFinished) patrols and \(sentOut.searches) searches through the scheduler, "
                + "\(home.patrolsFinished) and \(home.searches) at home"
        }
        if sentOut.sent < home.patrolsFinished { return "\(sentOut.sent) guards sent for \(home.patrolsFinished) patrols" }
        let expansions = WatchCrowd.expansionsOfAPatrol
        if expansions < 500 { return "a patrol is found in \(expansions) states: no harder than without the distractions" }
        // Not waited for, they still all come home and nobody is left stuck.
        let loose = WatchCrowd(size: 80, scheduled: true)
        let finishedInTheRunIn = loose.patrolsFinished
        for _ in 0..<200 { _ = loose.step(waitingForAnswers: false) }
        loose.gather()
        if loose.awayNow > 0 || loose.stuck > 0 { return "\(loose.awayNow) guards never came back, \(loose.stuck) are stuck" }
        if loose.patrolsFinished == finishedInTheRunIn { return "no patrol was finished when nobody waited" }
        return nil
    }

    // Counted on a crowd of two hundred, three patrols long: what is
    // counted is what the guards do, which is the same at any size, and a
    // debug build has two of these crowds to run.
    let counts: (Bool) -> [Count] = { scheduled in
        let counted = WatchCrowd(size: 200, scheduled: scheduled)
        for _ in 0..<120 { _ = counted.step(waitingForAnswers: true) }
        return [
            Count("agents", counted.size), Count("frames", Crowd.runIn + 120), Count("searches", counted.searches),
            Count("patrolsFinished", counted.patrolsFinished), Count("stuck", counted.stuck),
            Count("updatesWithAnAction", counted.busy),
        ] + (scheduled ? [Count("sentToTheScheduler", counted.sent)] : [])
    }

    // The crowds that are timed are made when first run: making one is two
    // thousand searches, which a run that leaves these rows out can do
    // without.
    let size = 2000
    let name = "one frame for \(size) agents, searches of 800 states"

    var home: WatchCrowd?
    registry.add("scheduler", name, variant: "every agent searching in its update", unit: "frame",
                 repeatable: false, counters: { counts(false) }, check: behaves) { n in
        let crowd = home ?? WatchCrowd(size: size, scheduled: false)
        home = crowd
        var sum = 0
        for _ in 0..<n { sum &+= crowd.step(waitingForAnswers: true) }
        return sum
    }

    var waitedFor: WatchCrowd?
    registry.add("scheduler", name, variant: "searches sent to the scheduler and waited for", unit: "frame",
                 repeatable: false, counters: { counts(true) }) { n in
        let crowd = waitedFor ?? WatchCrowd(size: size, scheduled: true)
        waitedFor = crowd
        var sum = 0
        for _ in 0..<n { sum &+= crowd.step(waitingForAnswers: true) }
        return sum
    }

    // The same frames with the waiting left out of the time: what the
    // game's own thread does for a frame — the updates that do not search,
    // the sending, and putting the answers in place — while the searching
    // is somebody else's. A game does not wait at all; it collects in a
    // task, a frame or two later.
    var ownThread: WatchCrowd?
    registry.add("scheduler", name, variant: "searches sent to the scheduler, the frame's own thread only",
                 unit: "frame", repeatable: false) { n in
        let crowd = ownThread ?? WatchCrowd(size: size, scheduled: true)
        crowd.waitsOffTheClock = true
        ownThread = crowd
        var sum = 0
        for _ in 0..<n { sum &+= crowd.step(waitingForAnswers: true) }
        return sum
    }
}
