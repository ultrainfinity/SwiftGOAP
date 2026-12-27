/// How soon a request deserves an answer, among those waiting for one.
///
/// A scheduler takes up the waiting request of the highest priority first,
/// and among equals the one that has waited longest. The four named here
/// are places to start; any `Int` will do — the distance to the player,
/// negated, say.
public struct GOAPPlanPriority: RawRepresentable, Comparable, Hashable, Sendable {
    /// The priority as a number: the higher, the sooner.
    public var rawValue: Int

    /// A priority of your own, anywhere among or beyond the four named.
    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// For whoever nobody is looking at: -100.
    public static let background = GOAPPlanPriority(rawValue: -100)
    /// 0.
    public static let normal = GOAPPlanPriority(rawValue: 0)
    /// 100.
    public static let high = GOAPPlanPriority(rawValue: 100)
    /// For whoever cannot wait — in a fight, on screen: 200.
    public static let urgent = GOAPPlanPriority(rawValue: 200)

    /// Priorities compare as their numbers do.
    public static func < (left: GOAPPlanPriority, right: GOAPPlanPriority) -> Bool {
        left.rawValue < right.rawValue
    }
}

/// One of a scheduler's workers, as the work it runs sees it.
///
/// A worker runs one piece of work at a time, so what it keeps is safe
/// without a lock: a `GOAPSubPlanCache` of its own, most of all, which
/// would otherwise have nowhere to live between two pieces of work.
///
/// ```swift
/// scheduler.submit(for: guardID) { worker in
///     worker.withState(startingAs: GOAPSubPlanCache<Prim>(capacity: 512)) { cache in
///         planner.planHierarchically(from: state.unshared(), goal: goal, tasks: tasks, cache: &cache)
///     }
/// }
/// ```
public struct GOAPPlanWorker: Sendable {
    /// Which of the scheduler's workers this is, counted from 0.
    public let index: Int

    /// What the worker keeps, by type.
    var kept: [ObjectIdentifier: any Sendable] = [:]

    init(index: Int) {
        self.index = index
    }

    /// Runs `body` on the value of type `Value` this worker keeps, which is
    /// `initial` the first time and afterwards whatever `body` last left.
    ///
    /// A worker keeps one value of each type. To keep several of a kind — a
    /// cache for each kind of agent — keep them in a dictionary, or give
    /// each a type of its own. Workers do not share: with four workers
    /// there are four caches, each knowing what its own worker has met.
    public mutating func withState<Value: Sendable, Result>(
        startingAs initial: @autoclosure () -> Value,
        _ body: (inout Value) throws -> Result
    ) rethrows -> Result {
        let key = ObjectIdentifier(Value.self)
        // Taken out while it is worked on, so that changing it copies nothing.
        var value = (kept.removeValue(forKey: key) as? Value) ?? initial()
        defer { kept[key] = value }
        return try body(&value)
    }
}

/// Where a worker lives. Work is run on the worker in its place, so that
/// nobody ever holds a second copy of what the worker keeps — a copy held
/// anywhere would make the first change to a cache copy the whole cache.
///
/// One task has a seat at a time: the scheduler's own task hands it to the
/// task that runs a piece of work and gets it back when that is done, and
/// in between does not look inside.
final class GOAPPlanWorkerSeat: @unchecked Sendable {
    private var worker: GOAPPlanWorker

    init(index: Int) {
        worker = GOAPPlanWorker(index: index)
    }

    func run<Output>(_ work: (inout GOAPPlanWorker) -> Output) -> Output {
        work(&worker)
    }
}

/// An agent as an update left it, with what that update said: what
/// `GOAPPlanScheduler.submitUpdate` hands back.
public struct GOAPAgentTurn<Action: GOAPAction>: Sendable {
    /// The agent after the update. It takes the place of the one that was
    /// sent.
    public let agent: GOAPAgent<Action>
    /// What the update said to stop, begin and carry on with.
    public let update: GOAPAgentUpdate<Action>

    /// A turn made by work of your own: an agent, and what its update said.
    /// `GOAPPlanScheduler.submitUpdate` makes the ones it answers with.
    public init(agent: GOAPAgent<Action>, update: GOAPAgentUpdate<Action>) {
        self.agent = agent
        self.update = update
    }
}

/// Plans for a crowd away from the thread that runs the game.
///
/// A search takes the time it takes, and a frame has none to spare. A
/// scheduler takes requests from the thread that cannot wait — each a piece
/// of work under the id of whoever it is for — runs a few at a time on
/// background tasks, and keeps the answers until they are asked for:
///
/// ```swift
/// let scheduler = GOAPPlanScheduler<NPC.ID, GOAPSearchReport<Move>>(maxConcurrentSearches: 3)
///
/// // Each frame, for whoever needs a plan:
/// scheduler.submitSearch(for: npc.id, priority: npc.isOnScreen ? .high : .background,
///                        from: npc.state, goal: npc.goal, actions: moves)
///
/// // And once a frame, from a task:
/// for answer in await scheduler.drainCompleted() {
///     npcs[answer.id]?.take(answer.output)
/// }
/// ```
///
/// **One request for each id.** A request for an id that already has one
/// takes its place: the older is given up — dropped if it was waiting,
/// told to stop if it was running, thrown away if its answer was waiting to
/// be collected — and the scheduler hands out no answer to it. A request that
/// replaces a waiting one keeps that one's place in the queue, so an agent
/// that asks again every frame is not sent to the back every frame. One
/// that replaces a request already running starts over: do not ask again
/// for the sake of asking, or nothing will ever finish.
///
/// **Order.** Waiting requests are taken up by `GOAPPlanPriority`, highest
/// first, and among equals in the order they came. Nothing running is
/// interrupted for a request of higher priority; it waits for the next
/// worker to come free.
///
/// **Stopping.** Work that is given up is running in a task that has been
/// cancelled. A planner stops for that when its `stopsWhenTaskIsCancelled`
/// is set, which `submitSearch` and `submitUpdate` see to; work of your own
/// has to set it, or will run to its end with a worker waiting on it. A
/// limit on the time of one search is the planner's as well: `timeBudget`
/// counts from when the search begins, not from when it was asked for.
///
/// **Sharing.** Searches on several threads can read one list of actions:
/// a search holds the list it was given and takes nothing more from it.
/// Actions from a closure are another matter when the closure hands out
/// one and the same array — `actionsFor: { _ in actions }`. Every state a
/// search expands is then handed a reference to that array, and each is a
/// count kept in the array, written by every thread at once: four `plan`
/// calls at once take nine to ten times as long as one, and a `search` or
/// an agent's update a quarter to a third longer. Where the actions do not
/// depend on the state, give the list.
///
/// States can share as well. A `RichWorldState` with numbers or text keeps
/// them in storage its copies share until one of them writes there, and
/// searches on several threads from copies of one state all count their
/// references in one place: four at once take about twice as long each as
/// one alone. `submitSearch` and `submitUpdate` see to it — the worker
/// searches from the state unshared, `WorldState.unshared()`. Work of your
/// own that plans from a state it was handed should ask for the same,
/// once, before it searches.
///
/// **Answers can be late.** An answer says what was true of the state the
/// request was made from. Before following a plan that has come back, ask
/// it where it stands in the world as it is now — `GOAPPlan.resumeIndex` —
/// and ask again if it stands nowhere. A `GOAPAgent` does that by itself at
/// every update.
///
/// **Calling it.** `submit`, `cancel(for:)` and `cancelAll()` return at
/// once and can be called from anywhere, a frame's update included. What
/// one thread asks for is done in the order it asked, a `drainCompleted()`
/// among them: an answer is handed out only if, when the scheduler comes to
/// that call, it is still the answer to the latest request for its id.
/// The answers of a `drainCompleted()` reach the caller a moment after the
/// scheduler has put them together, though. A caller that asks again, or
/// cancels, while a collection of its own is on its way can still be
/// handed the older answer by it: give each request a `revision` and look
/// at it on receipt, or do not ask while collecting.
/// Everything the scheduler knows is kept by one task of its own, so there
/// is no lock for a frame to wait on.
///
/// **Its own task** runs at `.high`, above the workers' default, so that it
/// can take a request or hand out answers while every worker is busy. Give
/// the workers `.high` as well, or as many of them as there are cores, and
/// it waits its turn with them: `drainCompleted()` then answers when a
/// worker next finishes. Where Swift's pool is one for all priorities, as
/// on Linux, that is so whenever the workers fill it.
///
/// A scheduler that is let go begins nothing more and tells the work in
/// hand to stop.
public final class GOAPPlanScheduler<ID: Hashable & Sendable, Output: Sendable>: Sendable {
    /// An answer, with whom it is for.
    public struct Completed: Sendable {
        /// The id the request was made under.
        public let id: ID
        /// The `revision` the request was given: a number of your choosing,
        /// handed back as it came.
        public let revision: Int
        /// What the work returned.
        public let output: Output
    }

    /// What a scheduler has on its hands, and what has become of the
    /// requests made of it. Every request ends as exactly one of
    /// `delivered`, `superseded` and `cancelled`, or is still on its way:
    /// with nothing waiting, running or undelivered, those three add up to
    /// `submitted`.
    public struct Statistics: Equatable, Sendable {
        /// Requests waiting for a worker.
        public var waiting = 0
        /// Workers at work — on a request, or on one that was given up and
        /// has not yet stopped.
        public var running = 0
        /// Answers waiting for `drainCompleted()`.
        public var undelivered = 0
        /// Requests made, ever.
        public var submitted = 0
        /// Requests a worker began.
        public var started = 0
        /// Answers handed out by `drainCompleted()`.
        public var delivered = 0
        /// Requests given up for a newer one under the same id.
        public var superseded = 0
        /// Requests given up by `cancel(for:)` or `cancelAll()`.
        public var cancelled = 0
    }

    typealias Work = @Sendable (inout GOAPPlanWorker) -> Output

    /// Everything that can be asked of the task that keeps the scheduler's
    /// state, by callers and by its own workers.
    enum Command: Sendable {
        case submit(id: ID, priority: Int, revision: Int, work: Work)
        case cancel(ID)
        case cancelAll
        case finished(id: ID, ticket: UInt64, seat: GOAPPlanWorkerSeat, output: Output)
        case drain(CheckedContinuation<[Completed], Never>)
        case whenIdle(CheckedContinuation<Void, Never>)
        case statistics(CheckedContinuation<Statistics, Never>)
    }

    let mailbox: AsyncStream<Command>.Continuation
    /// The task that keeps the state. Cancelled when the scheduler is let
    /// go, so that it stops reading: requests it had not yet come to are
    /// then never begun.
    let coordinator: Task<Void, Never>

    /// Creates a scheduler.
    ///
    /// - Parameters:
    ///   - maxConcurrentSearches: How many requests are worked on at once.
    ///     Each takes a thread of Swift's pool for as long as it runs, and
    ///     that pool has one for each core: leave some for everything else.
    ///     The default, 2, suits a phone; on a larger machine, one or two
    ///     fewer than `ProcessInfo.processInfo.activeProcessorCount`.
    ///   - taskPriority: The priority of the tasks that do the work, or
    ///     `nil` for the system's default. `.utility` keeps them out of the
    ///     way of whatever draws the frame. Keep it below `.high`, which is
    ///     the scheduler's own.
    public init(maxConcurrentSearches: Int = 2, taskPriority: TaskPriority? = nil) {
        precondition(maxConcurrentSearches > 0, "GOAPPlanScheduler: maxConcurrentSearches must be at least 1")
        let (commands, mailbox) = AsyncStream<Command>.makeStream()
        self.mailbox = mailbox
        // Above the workers' default, so that it is served first where the
        // pool tells priorities apart.
        coordinator = Task.detached(priority: .high) {
            var coordinator = Coordinator(
                workers: maxConcurrentSearches, taskPriority: taskPriority, mailbox: mailbox
            )
            for await command in commands {
                if Task.isCancelled { break }
                coordinator.handle(command)
            }
            coordinator.shutDown()
        }
    }

    deinit {
        coordinator.cancel()
        mailbox.finish()
    }

    // MARK: Asking

    /// Asks for `work` to be done for `id`, in place of anything asked for
    /// that id before. Returns at once.
    ///
    /// - Parameters:
    ///   - id: Whom the work is for.
    ///   - priority: How soon, among the requests waiting.
    ///   - revision: A number of your choosing — a frame, a count — handed
    ///     back with the answer.
    ///   - work: What to do. It runs once, in a task that is cancelled if
    ///     the request is given up, and has to be something that can stop
    ///     for that.
    public func submit(
        for id: ID,
        priority: GOAPPlanPriority = .normal,
        revision: Int = 0,
        _ work: @escaping @Sendable () -> Output
    ) {
        mailbox.yield(.submit(id: id, priority: priority.rawValue, revision: revision, work: { _ in work() }))
    }

    /// As `submit(for:priority:revision:_:)`, for work that keeps something
    /// with the worker that runs it: see `GOAPPlanWorker`.
    public func submit(
        for id: ID,
        priority: GOAPPlanPriority = .normal,
        revision: Int = 0,
        _ work: @escaping @Sendable (inout GOAPPlanWorker) -> Output
    ) {
        mailbox.yield(.submit(id: id, priority: priority.rawValue, revision: revision, work: work))
    }

    /// Gives up whatever was asked for `id`: its request if it is waiting,
    /// its work if that is running, its answer if that has not been
    /// collected. Returns at once; an id with nothing to give up is fine.
    public func cancel(for id: ID) {
        mailbox.yield(.cancel(id))
    }

    /// Gives up everything asked for and not yet collected.
    public func cancelAll() {
        mailbox.yield(.cancelAll)
    }

    // MARK: Collecting

    /// The answers that have come since the last call, in the order they
    /// came, each the answer to the latest request for its id as of the
    /// moment the scheduler takes up this call.
    ///
    /// Call it once a frame. From a frame's update that cannot wait, do it
    /// in a task and take the answers there:
    ///
    /// ```swift
    /// Task { @MainActor in
    ///     for answer in await scheduler.drainCompleted() { crowd.take(answer) }
    /// }
    /// ```
    public func drainCompleted() async -> [Completed] {
        await withCheckedContinuation { mailbox.yield(.drain($0)) }
    }

    /// Returns when nothing is waiting and no worker is at work, everything
    /// asked for before the call included. The answers are then all there
    /// for `drainCompleted()`. For tests, tools and the end of a level; a
    /// game has no reason to wait.
    public func waitUntilIdle() async {
        await withCheckedContinuation { mailbox.yield(.whenIdle($0)) }
    }

    /// What the scheduler has on its hands just now, and the counts so far.
    /// Requests that keep `waiting` growing are more than the workers can
    /// keep up with.
    public func statistics() async -> Statistics {
        await withCheckedContinuation { mailbox.yield(.statistics($0)) }
    }
}

// MARK: - Requests the library knows how to make

extension GOAPPlanScheduler {
    /// Asks for a search: `GOAPPlanner.search(from:goal:actions:)` on a
    /// worker, with the report as the answer.
    ///
    /// The planner is told to stop when the request is given up, whatever
    /// its own `stopsWhenTaskIsCancelled` says; its other limits —
    /// `maxNodes`, a time budget — are as you set them. Like a `GOAPAgent`,
    /// and unlike `search` called directly, it does not search for a goal
    /// the facts rule out: the report then says `.unreachable` with nothing
    /// expanded (see `GOAPPlanner.checksReachability`).
    ///
    /// Inlinable, like the planner's own entry points, and for the same
    /// reason: the search is then compiled for your state and action types,
    /// in your build, and not as code that works for any.
    @inlinable
    public func submitSearch<Action: GOAPAction>(
        for id: ID,
        priority: GOAPPlanPriority = .normal,
        revision: Int = 0,
        from state: Action.State,
        goal: Action.State.Conditions,
        actions: [Action],
        planner: GOAPPlanner<Action.State> = GOAPPlanner()
    ) where Output == GOAPSearchReport<Action> {
        var planner = planner
        planner.stopsWhenTaskIsCancelled = true
        submit(for: id, priority: priority, revision: revision) { [planner] in
            var stop = planner.makeStop()
            // From a state of the worker's own: the one that was sent may
            // share storage with those other workers are searching from.
            return planner.searchUnlessRuledOut(from: state.unshared(), goal: goal, actions: actions, stop: &stop)
        }
    }

    /// Asks for an agent to be updated on a worker: the searches an update
    /// on the frame's own thread left undone.
    ///
    /// The answer is the agent as that update left it, with what the update
    /// said. Put the agent in place of the one you sent and act on the
    /// update, as you would on one made at home:
    ///
    /// ```swift
    /// // On the frame's thread: everything but the searching.
    /// let update = npc.agent.update(observing: npc.state, searching: false)
    /// act(on: update, for: npc)
    /// if npc.agent.hasUnansweredSearches {
    ///     scheduler.submitUpdate(for: npc.id, of: npc.agent, observing: npc.state)
    ///     npc.isAway = true                       // leave it alone until it is back
    /// }
    ///
    /// // When the answer comes:
    /// npc.agent = turn.agent
    /// npc.isAway = false
    /// act(on: turn.update, for: npc)
    /// ```
    ///
    /// The world may have moved while the agent was away. Its next update
    /// at home sees that, as every update does, and ends what no longer
    /// fits. While it is away, do not update the copy you kept or tell it
    /// anything: what the two copies learn apart cannot be put together.
    /// Time that passes meanwhile is `elapsed` for the first update after.
    ///
    /// - Parameters:
    ///   - id: Whom the update is for.
    ///   - priority: How soon, among the requests waiting.
    ///   - revision: A number of your choosing, handed back with the answer.
    ///   - agent: The agent, as it is now.
    ///   - state: The world it is to be shown — the state of its latest
    ///     update, to finish what that update left.
    ///   - elapsed: Time to count for the update; none, by default, since
    ///     the update at home counted it.
    @inlinable
    public func submitUpdate<Action: GOAPAction>(
        for id: ID,
        priority: GOAPPlanPriority = .normal,
        revision: Int = 0,
        of agent: GOAPAgent<Action>,
        observing state: Action.State,
        elapsed: Int = 0
    ) where Output == GOAPAgentTurn<Action> {
        submit(for: id, priority: priority, revision: revision) {
            var agent = agent
            // Stops for the request being given up, and goes home with the
            // planner as it came.
            let watched = agent.planner.stopsWhenTaskIsCancelled
            agent.planner.stopsWhenTaskIsCancelled = true
            // Observing a state of the worker's own, as `submitSearch` does.
            let update = agent.update(observing: state.unshared(), elapsed: elapsed)
            agent.planner.stopsWhenTaskIsCancelled = watched
            return GOAPAgentTurn(agent: agent, update: update)
        }
    }
}

// MARK: - The task that keeps the state

extension GOAPPlanScheduler {
    /// Everything the scheduler knows. One task owns it and changes it, one
    /// command at a time, which is all the synchronising there is.
    struct Coordinator {
        struct Waiting {
            var work: Work
            var priority: Int
            var revision: Int
            /// When it came: its place among requests of one priority. A
            /// request that takes the place of a waiting one keeps it.
            let order: UInt64
        }

        struct Running {
            let ticket: UInt64
            let revision: Int
            let task: Task<Void, Never>
        }

        /// A place in the queue. It stands for a waiting request only while
        /// that request has this priority and this order: one that was
        /// started, given up or moved leaves its entry behind to be skipped.
        struct Entry {
            let priority: Int
            let order: UInt64
            let id: ID

            /// Whether this is taken up before `other`.
            func precedes(_ other: Entry) -> Bool {
                priority != other.priority ? priority > other.priority : order < other.order
            }
        }

        let mailbox: AsyncStream<Command>.Continuation
        let taskPriority: TaskPriority?
        let workerCount: Int
        /// Workers with nothing to do. The last to come back is the first
        /// to go out, so that work goes to whoever has kept the most.
        var free: [GOAPPlanWorkerSeat]
        var waiting: [ID: Waiting] = [:]
        /// A binary heap of the places in the queue, first on top.
        var queue: [Entry] = []
        /// The work in hand that is still wanted, by id. Work that was
        /// given up is not here: its worker comes back with a ticket nobody
        /// holds.
        var running: [ID: Running] = [:]
        /// Answers waiting to be collected, one for an id at most.
        var answers: [ID: (ticket: UInt64, revision: Int, output: Output)] = [:]
        /// The order the answers came in. An entry counts only while
        /// `answers` holds that ticket.
        var arrivals: [(id: ID, ticket: UInt64)] = []
        var idlers: [CheckedContinuation<Void, Never>] = []
        var nextOrder: UInt64 = 0
        var nextTicket: UInt64 = 0
        var totals = Statistics()

        init(workers: Int, taskPriority: TaskPriority?, mailbox: AsyncStream<Command>.Continuation) {
            self.mailbox = mailbox
            self.taskPriority = taskPriority
            workerCount = workers
            // Worker 0 on top.
            free = (0..<workers).reversed().map { GOAPPlanWorkerSeat(index: $0) }
        }

        var isIdle: Bool { waiting.isEmpty && free.count == workerCount }

        mutating func handle(_ command: Command) {
            switch command {
            case let .submit(id, priority, revision, work):
                submit(id, priority: priority, revision: revision, work: work)
            case let .cancel(id):
                totals.cancelled += giveUp(id)
                settle()
            case .cancelAll:
                totals.cancelled += waiting.count + running.count + answers.count
                waiting.removeAll()
                queue.removeAll()
                for work in running.values { work.task.cancel() }
                running.removeAll()
                answers.removeAll()
                arrivals.removeAll()
                settle()
            case let .finished(id, ticket, seat, output):
                free.append(seat)
                if let work = running[id], work.ticket == ticket {
                    running[id] = nil
                    answers[id] = (ticket, work.revision, output)
                    arrivals.append((id, ticket))
                }
                start()
                settle()
            case let .drain(reply):
                var out: [Completed] = []
                out.reserveCapacity(answers.count)
                for (id, ticket) in arrivals {
                    if let answer = answers[id], answer.ticket == ticket {
                        out.append(Completed(id: id, revision: answer.revision, output: answer.output))
                    }
                }
                answers.removeAll(keepingCapacity: true)
                arrivals.removeAll(keepingCapacity: true)
                totals.delivered += out.count
                reply.resume(returning: out)
            case let .whenIdle(reply):
                if isIdle { reply.resume() } else { idlers.append(reply) }
            case let .statistics(reply):
                var now = totals
                now.waiting = waiting.count
                now.running = workerCount - free.count
                now.undelivered = answers.count
                reply.resume(returning: now)
            }
        }

        /// Gives up everything held for `id`; returns how many requests
        /// that was.
        mutating func giveUp(_ id: ID) -> Int {
            var given = 0
            if waiting.removeValue(forKey: id) != nil { given += 1 }
            if let work = running.removeValue(forKey: id) {
                work.task.cancel()
                given += 1
            }
            if answers.removeValue(forKey: id) != nil { given += 1 }
            return given
        }

        mutating func submit(_ id: ID, priority: Int, revision: Int, work: @escaping Work) {
            totals.submitted += 1
            if var held = waiting[id] {
                // Takes the older request's place, at the priority asked for
                // now. An entry for the old priority stays behind, unused.
                totals.superseded += 1
                if held.priority != priority { push(Entry(priority: priority, order: held.order, id: id)) }
                held.work = work
                held.priority = priority
                held.revision = revision
                waiting[id] = held
            } else {
                totals.superseded += giveUp(id)
                waiting[id] = Waiting(work: work, priority: priority, revision: revision, order: nextOrder)
                push(Entry(priority: priority, order: nextOrder, id: id))
                nextOrder += 1
            }
            start()
        }

        /// Gives the free workers the first of what is waiting.
        mutating func start() {
            while !free.isEmpty, let entry = popFirstWaiting() {
                guard let request = waiting.removeValue(forKey: entry.id) else { continue }
                let seat = free.removeLast()
                let ticket = nextTicket
                nextTicket += 1
                totals.started += 1
                let id = entry.id
                let work = request.work
                let task = Task.detached(priority: taskPriority) { [mailbox] in
                    let output = seat.run(work)
                    mailbox.yield(.finished(id: id, ticket: ticket, seat: seat, output: output))
                }
                running[id] = Running(ticket: ticket, revision: request.revision, task: task)
            }
            // Entries left behind are skipped as they come up. Where so many
            // have been left that they outnumber the requests, start afresh.
            if queue.count > 2 * waiting.count + 64 {
                queue.removeAll(keepingCapacity: true)
                for (id, request) in waiting {
                    push(Entry(priority: request.priority, order: request.order, id: id))
                }
            }
            if arrivals.count > 2 * answers.count + 64 {
                arrivals.removeAll { answers[$0.id]?.ticket != $0.ticket }
            }
        }

        /// Lets go of whoever is waiting for the scheduler to have nothing
        /// to do, if that is so.
        mutating func settle() {
            guard !idlers.isEmpty, isIdle else { return }
            for idler in idlers { idler.resume() }
            idlers.removeAll()
        }

        /// The scheduler is gone: stop the work and leave nobody waiting.
        mutating func shutDown() {
            for work in running.values { work.task.cancel() }
            for idler in idlers { idler.resume() }
            idlers.removeAll()
        }

        // MARK: The queue

        /// The first place in the queue that still stands for a request.
        mutating func popFirstWaiting() -> Entry? {
            while let entry = pop() {
                if let request = waiting[entry.id], request.priority == entry.priority, request.order == entry.order {
                    return entry
                }
            }
            return nil
        }

        mutating func push(_ entry: Entry) {
            queue.append(entry)
            var child = queue.count - 1
            while child > 0 {
                let parent = (child - 1) / 2
                guard queue[child].precedes(queue[parent]) else { break }
                queue.swapAt(child, parent)
                child = parent
            }
        }

        mutating func pop() -> Entry? {
            guard let first = queue.first else { return nil }
            let last = queue.removeLast()
            if !queue.isEmpty {
                queue[0] = last
                var parent = 0
                while true {
                    var top = parent
                    let left = 2 * parent + 1
                    let right = left + 1
                    if left < queue.count, queue[left].precedes(queue[top]) { top = left }
                    if right < queue.count, queue[right].precedes(queue[top]) { top = right }
                    if top == parent { break }
                    queue.swapAt(parent, top)
                    parent = top
                }
            }
            return first
        }
    }
}
