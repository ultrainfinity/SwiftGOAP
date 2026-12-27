import Foundation
import XCTest
@testable import SwiftGOAP

/// `GOAPPlanScheduler`: what is asked for is done, a few at a time and the
/// most pressing first; a newer request takes the older one's place; and no
/// answer is handed out to a request that was given up.
///
/// A test here never holds a thread while it waits: work that has to wait
/// does so on something the test sets without waiting itself, and the test
/// waits for work by sleeping as a task does.
final class PlanSchedulerTests: XCTestCase {
    typealias Flat = BasicAction<BooleanWorldState>

    /// A value behind a lock, for work on several threads to write to.
    final class Shared<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value

        init(_ value: Value) { self.value = value }

        @discardableResult
        func change<Result>(_ body: (inout Value) -> Result) -> Result {
            lock.lock()
            defer { lock.unlock() }
            return body(&value)
        }

        var now: Value { change { $0 } }
    }

    /// Holds the calling thread until `flag` is set, or two seconds are up.
    /// For work on a worker; a test waits with `until(_:)`.
    static func wait(for flag: Shared<Bool>) {
        let limit = Date().addingTimeInterval(2)
        while !flag.now, Date() < limit { Thread.sleep(forTimeInterval: 0.0002) }
    }

    /// Waits until `flag` is set, or two seconds are up, without holding a
    /// thread the workers may need.
    static func until(_ flag: Shared<Bool>) async {
        let limit = Date().addingTimeInterval(2)
        while !flag.now, Date() < limit { try? await Task.sleep(nanoseconds: 200_000) }
    }

    // MARK: - Asking and collecting

    func testEveryRequestIsAnsweredOnceWithWhatItWasGiven() async {
        let scheduler = GOAPPlanScheduler<Int, String>(maxConcurrentSearches: 2)
        for id in 0..<40 {
            scheduler.submit(for: id, revision: id * 10) { "answer \(id)" }
        }
        await scheduler.waitUntilIdle()

        let answers = await scheduler.drainCompleted()
        XCTAssertEqual(answers.map(\.id).sorted(), Array(0..<40))
        for answer in answers {
            XCTAssertEqual(answer.output, "answer \(answer.id)")
            XCTAssertEqual(answer.revision, answer.id * 10)
        }
        let again = await scheduler.drainCompleted()
        XCTAssertTrue(again.isEmpty, "an answer is handed out once")

        let statistics = await scheduler.statistics()
        XCTAssertEqual(statistics.submitted, 40)
        XCTAssertEqual(statistics.started, 40)
        XCTAssertEqual(statistics.delivered, 40)
        XCTAssertEqual(statistics.superseded, 0)
        XCTAssertEqual(statistics.cancelled, 0)
        XCTAssertEqual(statistics.waiting, 0)
        XCTAssertEqual(statistics.running, 0)
        XCTAssertEqual(statistics.undelivered, 0)
    }

    func testAnIdleSchedulerSaysSoAtOnceAndHasNothingToHandOut() async {
        let scheduler = GOAPPlanScheduler<String, Int>()
        await scheduler.waitUntilIdle()
        let answers = await scheduler.drainCompleted()
        XCTAssertTrue(answers.isEmpty)
        scheduler.cancel(for: "nobody")
        scheduler.cancelAll()
        let statistics = await scheduler.statistics()
        XCTAssertEqual(statistics, GOAPPlanScheduler<String, Int>.Statistics())
    }

    func testNoMoreRunAtOnceThanWasAllowed() async {
        for allowed in 1...3 {
            let scheduler = GOAPPlanScheduler<Int, Int>(maxConcurrentSearches: allowed)
            // Now at work, and the most there ever were.
            let atWork = Shared((now: 0, most: 0))
            for id in 0..<24 {
                scheduler.submit(for: id) {
                    atWork.change {
                        $0.now += 1
                        $0.most = max($0.most, $0.now)
                    }
                    // Long enough for the others to be started, if they were going to be.
                    Thread.sleep(forTimeInterval: 0.003)
                    atWork.change { $0.now -= 1 }
                    return id
                }
            }
            await scheduler.waitUntilIdle()
            XCTAssertLessThanOrEqual(atWork.now.most, allowed)
            XCTAssertGreaterThanOrEqual(atWork.now.most, 1)
            // With threads to spare, more than one is at work at a time.
            if ProcessInfo.processInfo.activeProcessorCount >= 4 {
                XCTAssertGreaterThanOrEqual(atWork.now.most, min(allowed, 2))
            }
            let answers = await scheduler.drainCompleted()
            XCTAssertEqual(answers.count, 24)
        }
    }

    // MARK: - Order

    func testTheMostPressingWaitingRequestIsTakenUpFirstAndAmongEqualsTheOldest() async {
        let scheduler = GOAPPlanScheduler<String, Int>(maxConcurrentSearches: 1)
        let go = Shared(false)
        let order = Shared<[String]>([])
        // Holds the one worker while the others are asked for.
        scheduler.submit(for: "first") {
            Self.wait(for: go)
            order.change { $0.append("first") }
            return 0
        }
        let asked: [(String, GOAPPlanPriority)] = [
            ("b1", .background), ("n1", .normal), ("u1", .urgent), ("h1", .high),
            ("n2", .normal), ("b2", .background), ("u2", .urgent), ("h2", .high),
            ("near", GOAPPlanPriority(rawValue: 150)), ("n3", .normal),
        ]
        for (id, priority) in asked {
            scheduler.submit(for: id, priority: priority) {
                order.change { $0.append(id) }
                return 0
            }
        }
        go.change { $0 = true }
        await scheduler.waitUntilIdle()
        XCTAssertEqual(order.now, ["first", "u1", "u2", "near", "h1", "h2", "n1", "n2", "n3", "b1", "b2"])
    }

    func testPrioritiesCompareAsTheirNumbers() {
        XCTAssertLessThan(GOAPPlanPriority.background, .normal)
        XCTAssertLessThan(GOAPPlanPriority.normal, .high)
        XCTAssertLessThan(GOAPPlanPriority.high, .urgent)
        XCTAssertEqual(GOAPPlanPriority.normal, GOAPPlanPriority(rawValue: 0))
        XCTAssertGreaterThan(GOAPPlanPriority(rawValue: 1), .normal)
    }

    // MARK: - A newer request takes the older one's place

    func testARequestThatReplacesAWaitingOneIsTheOnlyOneAnswered() async {
        let scheduler = GOAPPlanScheduler<String, String>(maxConcurrentSearches: 1)
        let go = Shared(false)
        let ran = Shared<[String]>([])
        scheduler.submit(for: "blocker") {
            Self.wait(for: go)
            return "blocker"
        }
        for attempt in 1...5 {
            scheduler.submit(for: "a", revision: attempt) {
                ran.change { $0.append("a\(attempt)") }
                return "a\(attempt)"
            }
        }
        go.change { $0 = true }
        await scheduler.waitUntilIdle()

        XCTAssertEqual(ran.now, ["a5"], "work that was replaced before it began never runs")
        let answers = await scheduler.drainCompleted()
        XCTAssertEqual(answers.map(\.output), ["blocker", "a5"])
        XCTAssertEqual(answers.last?.revision, 5)
        let statistics = await scheduler.statistics()
        XCTAssertEqual(statistics.submitted, 6)
        XCTAssertEqual(statistics.started, 2)
        XCTAssertEqual(statistics.superseded, 4)
        XCTAssertEqual(statistics.delivered, 2)
    }

    func testARequestThatReplacesAWaitingOneKeepsItsPlaceInTheQueue() async {
        let scheduler = GOAPPlanScheduler<String, Int>(maxConcurrentSearches: 1)
        let go = Shared(false)
        let order = Shared<[String]>([])
        scheduler.submit(for: "blocker") {
            Self.wait(for: go)
            return 0
        }
        for id in ["a", "b", "c"] {
            scheduler.submit(for: id) {
                order.change { $0.append("\(id), as first asked") }
                return 0
            }
        }
        // Asked again, last of all: still ahead of b and c.
        scheduler.submit(for: "a") {
            order.change { $0.append("a") }
            return 0
        }
        go.change { $0 = true }
        await scheduler.waitUntilIdle()
        XCTAssertEqual(order.now, ["a", "b, as first asked", "c, as first asked"])
    }

    func testARequestAskedAgainWithAnotherPriorityMovesToItAndBack() async {
        let scheduler = GOAPPlanScheduler<String, Int>(maxConcurrentSearches: 1)
        let go = Shared(false)
        let order = Shared<[String]>([])
        func note(_ id: String) -> @Sendable () -> Int {
            { order.change { $0.append(id) }; return 0 }
        }
        scheduler.submit(for: "blocker") {
            Self.wait(for: go)
            return 0
        }
        scheduler.submit(for: "a", priority: .normal, note("a"))
        scheduler.submit(for: "b", priority: .normal, note("b"))
        scheduler.submit(for: "c", priority: .normal, note("c"))
        scheduler.submit(for: "d", priority: .normal, note("d"))
        // c becomes urgent; b is put off; d goes up and comes back down,
        // which leaves it where it was, behind a.
        scheduler.submit(for: "c", priority: .urgent, note("c"))
        scheduler.submit(for: "b", priority: .background, note("b"))
        scheduler.submit(for: "d", priority: .high, note("d"))
        scheduler.submit(for: "d", priority: .normal, note("d"))
        go.change { $0 = true }
        await scheduler.waitUntilIdle()
        XCTAssertEqual(order.now, ["c", "a", "d", "b"])
        let answers = await scheduler.drainCompleted()
        XCTAssertEqual(answers.count, 5, "one answer for each id, however often it was asked for")
    }

    func testWorkThatIsReplacedWhileRunningIsToldToStopAndItsAnswerThrownAway() async {
        let scheduler = GOAPPlanScheduler<String, String>(maxConcurrentSearches: 1)
        let began = Shared(false)
        let sawItWasGivenUp = Shared(false)
        scheduler.submit(for: "a", revision: 1) {
            began.change { $0 = true }
            let limit = Date().addingTimeInterval(5)
            while !Task.isCancelled, Date() < limit { Thread.sleep(forTimeInterval: 0.0002) }
            sawItWasGivenUp.change { $0 = Task.isCancelled }
            return "old"
        }
        await Self.until(began)
        scheduler.submit(for: "a", revision: 2) { "new" }
        await scheduler.waitUntilIdle()

        XCTAssertTrue(sawItWasGivenUp.now, "the task the old work ran in was cancelled")
        let answers = await scheduler.drainCompleted()
        XCTAssertEqual(answers.map(\.output), ["new"])
        XCTAssertEqual(answers.first?.revision, 2)
        let statistics = await scheduler.statistics()
        XCTAssertEqual(statistics.superseded, 1)
        XCTAssertEqual(statistics.started, 2)
    }

    func testWorkThatWasReplacedCannotAnswerForItsReplacement() async {
        // Two workers, so that the replacement is running while the work it
        // replaced is still on its way out — and comes back first.
        let scheduler = GOAPPlanScheduler<String, String>(maxConcurrentSearches: 2)
        let oldBegan = Shared(false)
        let oldIsBack = Shared(false)
        let newBegan = Shared(false)
        scheduler.submit(for: "a", revision: 1) {
            oldBegan.change { $0 = true }
            let limit = Date().addingTimeInterval(5)
            while !Task.isCancelled, Date() < limit { Thread.sleep(forTimeInterval: 0.0002) }
            // Given up, it waits to see its replacement at work before it returns.
            Self.wait(for: newBegan)
            oldIsBack.change { $0 = true }
            return "old"
        }
        await Self.until(oldBegan)
        scheduler.submit(for: "a", revision: 2) {
            newBegan.change { $0 = true }
            // Long enough for the old answer to have reached the scheduler.
            Self.wait(for: oldIsBack)
            Thread.sleep(forTimeInterval: 0.02)
            return "new"
        }
        await scheduler.waitUntilIdle()

        XCTAssertTrue(oldIsBack.now)
        let answers = await scheduler.drainCompleted()
        XCTAssertEqual(answers.map(\.output), ["new"])
        XCTAssertEqual(answers.first?.revision, 2)
    }

    func testAnAnswerNotYetCollectedIsThrownAwayWhenItsIdAsksAgain() async {
        let scheduler = GOAPPlanScheduler<String, String>(maxConcurrentSearches: 2)
        scheduler.submit(for: "a") { "old" }
        scheduler.submit(for: "b") { "b" }
        await scheduler.waitUntilIdle()

        // Asked again and collected at once, the new work held up: the old
        // answer must not come out, and the new one is not there yet.
        let go = Shared(false)
        scheduler.submit(for: "a") {
            Self.wait(for: go)
            return "new"
        }
        let early = await scheduler.drainCompleted()
        XCTAssertEqual(early.map(\.output), ["b"])
        go.change { $0 = true }
        await scheduler.waitUntilIdle()
        let late = await scheduler.drainCompleted()
        XCTAssertEqual(late.map(\.output), ["new"])
        let statistics = await scheduler.statistics()
        XCTAssertEqual(statistics.superseded, 1)
        XCTAssertEqual(statistics.delivered, 2)
        XCTAssertEqual(statistics.submitted, statistics.delivered + statistics.superseded + statistics.cancelled)
    }

    // MARK: - Giving up

    func testCancellingGivesUpWaitingRunningAndUncollected() async {
        let scheduler = GOAPPlanScheduler<String, String>(maxConcurrentSearches: 1)
        scheduler.submit(for: "done") { "done" }
        await scheduler.waitUntilIdle()

        let began = Shared(false)
        let ran = Shared<[String]>([])
        scheduler.submit(for: "running") {
            began.change { $0 = true }
            let limit = Date().addingTimeInterval(5)
            while !Task.isCancelled, Date() < limit { Thread.sleep(forTimeInterval: 0.0002) }
            return "running"
        }
        scheduler.submit(for: "waiting") {
            ran.change { $0.append("waiting") }
            return "waiting"
        }
        scheduler.submit(for: "kept") {
            ran.change { $0.append("kept") }
            return "kept"
        }
        await Self.until(began)
        scheduler.cancel(for: "done")
        scheduler.cancel(for: "running")
        scheduler.cancel(for: "waiting")
        scheduler.cancel(for: "never asked for")
        await scheduler.waitUntilIdle()

        XCTAssertEqual(ran.now, ["kept"])
        let answers = await scheduler.drainCompleted()
        XCTAssertEqual(answers.map(\.output), ["kept"])
        let statistics = await scheduler.statistics()
        XCTAssertEqual(statistics.cancelled, 3)
        XCTAssertEqual(statistics.delivered, 1)
        XCTAssertEqual(statistics.submitted, 4)
    }

    func testCancellingEverythingLeavesNothingToCollect() async {
        let scheduler = GOAPPlanScheduler<Int, Int>(maxConcurrentSearches: 2)
        scheduler.submit(for: -1) { -1 }
        await scheduler.waitUntilIdle()
        let ran = Shared(0)
        for id in 0..<50 {
            scheduler.submit(for: id) {
                ran.change { $0 += 1 }
                let limit = Date().addingTimeInterval(5)
                while !Task.isCancelled, Date() < limit { Thread.sleep(forTimeInterval: 0.0002) }
                return id
            }
        }
        scheduler.cancelAll()
        await scheduler.waitUntilIdle()

        XCTAssertLessThanOrEqual(ran.now, 2, "only what had already begun ever ran")
        let answers = await scheduler.drainCompleted()
        XCTAssertTrue(answers.isEmpty)
        let statistics = await scheduler.statistics()
        XCTAssertEqual(statistics.cancelled, 51)
        XCTAssertEqual(statistics.submitted, 51)

        // And it goes on working.
        scheduler.submit(for: 7) { 7 }
        await scheduler.waitUntilIdle()
        let after = await scheduler.drainCompleted()
        XCTAssertEqual(after.map(\.output), [7])
    }

    func testASchedulerThatIsLetGoBeginsNothingMore() async {
        // Twenty requests each, on two workers, of work that goes on until
        // it is told to stop: no more than the two workers' worth can ever
        // begin, whatever was still waiting when the scheduler was let go.
        let begun = Shared(0)
        for _ in 0..<40 {
            let scheduler = GOAPPlanScheduler<Int, Int>(maxConcurrentSearches: 2)
            for id in 0..<20 {
                scheduler.submit(for: id) {
                    begun.change { $0 += 1 }
                    let limit = Date().addingTimeInterval(5)
                    while !Task.isCancelled, Date() < limit { Thread.sleep(forTimeInterval: 0.0002) }
                    return id
                }
            }
        }
        // Long enough for anything that was going to begin.
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertLessThanOrEqual(begun.now, 40 * 2)
    }

    func testASchedulerThatIsLetGoStopsItsWork() async {
        let began = Shared(false)
        let stopped = Shared(false)
        do {
            let scheduler = GOAPPlanScheduler<Int, Int>(maxConcurrentSearches: 1)
            scheduler.submit(for: 0) {
                began.change { $0 = true }
                let limit = Date().addingTimeInterval(5)
                while !Task.isCancelled, Date() < limit { Thread.sleep(forTimeInterval: 0.0002) }
                stopped.change { $0 = Task.isCancelled }
                return 0
            }
            await Self.until(began)
        }
        let limit = Date().addingTimeInterval(2)
        while !stopped.now, Date() < limit { try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(stopped.now)
    }

    // MARK: - Many hands

    func testManyThreadsAskingAtOnceEachGetTheAnswerToTheirLatestRequest() async {
        let scheduler = GOAPPlanScheduler<Int, Int>(maxConcurrentSearches: 3)
        let threads = 8
        let idsEach = 40
        let rounds = 25
        await withTaskGroup(of: Void.self) { group in
            for thread in 0..<threads {
                group.addTask {
                    // Each thread has ids of its own and asks for every one
                    // of them again and again, with a breath now and then.
                    for round in 1...rounds {
                        for slot in 0..<idsEach {
                            let id = thread * 1_000 + slot
                            scheduler.submit(
                                for: id,
                                priority: GOAPPlanPriority(rawValue: (id &* 31 + round) % 5),
                                revision: round
                            ) { id * 100 + round }
                        }
                        if round % 5 == 0 { await Task.yield() }
                    }
                }
            }
        }
        await scheduler.waitUntilIdle()

        let answers = await scheduler.drainCompleted()
        XCTAssertEqual(answers.count, threads * idsEach, "one answer for each id")
        XCTAssertEqual(Set(answers.map(\.id)).count, threads * idsEach)
        for answer in answers {
            XCTAssertEqual(answer.revision, rounds, "id \(answer.id): not the latest request")
            XCTAssertEqual(answer.output, answer.id * 100 + rounds)
        }
        let statistics = await scheduler.statistics()
        XCTAssertEqual(statistics.submitted, threads * idsEach * rounds)
        XCTAssertEqual(statistics.delivered, threads * idsEach)
        XCTAssertEqual(statistics.cancelled, 0)
        XCTAssertEqual(statistics.submitted, statistics.delivered + statistics.superseded)
    }

    func testCollectingWhileOthersAskNeverHandsOutAnAnswerTwiceOrAnOlderAfterANewer() async {
        let scheduler = GOAPPlanScheduler<Int, Int>(maxConcurrentSearches: 2)
        let ids = 60
        let rounds = 40
        let asking = Task {
            for round in 1...rounds {
                for id in 0..<ids {
                    scheduler.submit(for: id, revision: round) { round }
                }
                await Task.yield()
            }
        }
        // Collected all the while: an id's answers come in the order they
        // were asked for, and none comes twice.
        var latest: [Int: Int] = [:]
        var collected = 0
        func take(_ answers: [GOAPPlanScheduler<Int, Int>.Completed]) {
            for answer in answers {
                XCTAssertEqual(answer.output, answer.revision)
                XCTAssertGreaterThan(answer.revision, latest[answer.id] ?? 0, "id \(answer.id)")
                latest[answer.id] = answer.revision
                collected += 1
            }
        }
        for _ in 0..<200 {
            take(await scheduler.drainCompleted())
            await Task.yield()
        }
        await asking.value
        await scheduler.waitUntilIdle()
        take(await scheduler.drainCompleted())

        XCTAssertEqual(latest.count, ids)
        XCTAssertTrue(latest.values.allSatisfy { $0 == rounds }, "the last answer for each id is to its last request")
        let statistics = await scheduler.statistics()
        XCTAssertEqual(statistics.delivered, collected)
        XCTAssertEqual(statistics.submitted, statistics.delivered + statistics.superseded)
    }

    // MARK: - What a worker keeps

    func testAWorkerKeepsWhatItsWorkLeavesWithIt() async {
        let scheduler = GOAPPlanScheduler<Int, [Int]>(maxConcurrentSearches: 3)
        let pieces = 90
        for id in 0..<pieces {
            scheduler.submit(for: id) { worker in
                // How many pieces this worker has done, of two kinds kept apart.
                let count = worker.withState(startingAs: 0) { (count: inout Int) -> Int in
                    count += 1
                    return count
                }
                let names = worker.withState(startingAs: [String]()) { (names: inout [String]) -> Int in
                    names.append("piece \(id)")
                    return names.count
                }
                return [worker.index, count, names]
            }
        }
        await scheduler.waitUntilIdle()
        let answers = await scheduler.drainCompleted()
        XCTAssertEqual(answers.count, pieces)

        var counts: [Int: [Int]] = [:]
        for answer in answers {
            XCTAssertTrue((0..<3).contains(answer.output[0]))
            XCTAssertEqual(answer.output[1], answer.output[2], "both things kept have been kept as long")
            counts[answer.output[0], default: []].append(answer.output[1])
        }
        // Each worker counted its own pieces: 1, 2, 3… with none missed.
        for (worker, seen) in counts {
            XCTAssertEqual(seen.sorted(), Array(1...seen.count), "worker \(worker)")
        }
        XCTAssertEqual(counts.values.map(\.count).reduce(0, +), pieces)
    }

    func testWhatAWorkerKeepsIsHeldByNobodyElseWhileWorkRuns() async {
        // Through a scheduler, request after request: the worker has to
        // reach its task as the only holder of what it keeps, or the first
        // change to a cache would copy the whole cache every time.
        let scheduler = GOAPPlanScheduler<Int, Bool>(maxConcurrentSearches: 2)
        for id in 0..<24 {
            scheduler.submit(for: id) { worker in
                worker.withState(startingAs: Kept()) { (kept: inout Kept) -> Bool in
                    kept.count += 1
                    return isKnownUniquelyReferenced(&kept.owner)
                }
            }
            if id % 3 == 0 { await scheduler.waitUntilIdle() }
        }
        await scheduler.waitUntilIdle()
        let answers = await scheduler.drainCompleted()
        XCTAssertEqual(answers.count, 24)
        XCTAssertTrue(answers.allSatisfy(\.output), "what a worker keeps was shared with somebody")
    }

    func testWhatAWorkerKeepsIsNotCopiedWhileItIsWorkedOn() {
        var worker = GOAPPlanWorker(index: 0)
        worker.withState(startingAs: Kept()) { (kept: inout Kept) in kept.count = 4 }
        // Nobody else holds it while it is worked on: changing it copies nothing.
        let alone = worker.withState(startingAs: Kept()) { (kept: inout Kept) -> Bool in
            isKnownUniquelyReferenced(&kept.owner)
        }
        XCTAssertTrue(alone)
        XCTAssertEqual(worker.withState(startingAs: Kept()) { (kept: inout Kept) in kept.count }, 4)

        XCTAssertThrowsError(try worker.withState(startingAs: 0) { (number: inout Int) in
            number = 9
            throw Stopped()
        })
        XCTAssertEqual(worker.withState(startingAs: 7) { (number: inout Int) in number }, 9, "kept even when the work threw")
    }

    /// Something to keep that can say whether anybody else holds it.
    struct Kept: Sendable {
        final class Owner: Sendable {}
        var owner = Owner()
        var count = 0
    }

    struct Stopped: Error {}

    // MARK: - Searches

    /// Actions over three facts: an axe, wood, a fire.
    static let camp: [Flat] = [
        Flat(name: "getAxe", cost: 2, preconditions: facts([:]), effects: facts([0: true])),
        Flat(name: "chop", cost: 3, preconditions: facts([0: true]), effects: facts([1: true])),
        Flat(name: "gather", cost: 9, preconditions: facts([:]), effects: facts([1: true])),
        Flat(name: "light", cost: 1, preconditions: facts([1: true]), effects: facts([2: true])),
    ]

    static func facts(_ values: [Int: Bool]) -> BooleanWorldState {
        var state = BooleanWorldState()
        for (fact, value) in values { state.set(fact, to: value) }
        return state
    }

    /// A problem with no plan that takes a search of some three million
    /// states to find that out: twenty facts to switch freely, and a goal
    /// that needs two others at once which no action leaves both true.
    static func hopeless() -> (start: BooleanWorldState, goal: BooleanWorldState, actions: [Flat]) {
        var actions: [Flat] = []
        var start: [Int: Bool] = [20: false, 21: false, 22: false]
        for fact in 0..<20 {
            start[fact] = false
            actions.append(Flat(name: "on\(fact)", cost: 1, preconditions: facts([fact: false]), effects: facts([fact: true])))
            actions.append(Flat(name: "off\(fact)", cost: 1, preconditions: facts([fact: true]), effects: facts([fact: false])))
        }
        actions.append(Flat(name: "left", cost: 1, preconditions: facts([:]), effects: facts([20: true, 21: false])))
        actions.append(Flat(name: "right", cost: 1, preconditions: facts([:]), effects: facts([21: true, 20: false])))
        actions.append(Flat(name: "both", cost: 1, preconditions: facts([20: true, 21: true]), effects: facts([22: true])))
        return (facts(start), facts([22: true]), actions)
    }

    /// How often a planner looks whether to stop in a search of `hopeless()`
    /// that runs to its end: once for every 64 of its states.
    static let looksInAHopelessSearch = (3 << 20) / 64

    func testASearchAskedForIsTheSearchThePlannerMakes() async {
        let scheduler = GOAPPlanScheduler<String, GOAPSearchReport<Flat>>(maxConcurrentSearches: 2)
        let start = Self.facts([0: false, 1: false, 2: false])
        let fire = Self.facts([2: true])
        let planner = GOAPPlanner<BooleanWorldState>(maxNodes: 500)
        scheduler.submitSearch(for: "fire", from: start, goal: fire, actions: Self.camp, planner: planner)
        scheduler.submitSearch(for: "already", from: Self.facts([2: true]), goal: fire, actions: Self.camp)
        // Nothing gives fact 5: turned away without a search.
        scheduler.submitSearch(for: "never", from: start, goal: Self.facts([5: true]), actions: Self.camp)
        await scheduler.waitUntilIdle()

        let answers = await scheduler.drainCompleted()
        let reports = Dictionary(uniqueKeysWithValues: answers.map { ($0.id, $0.output) })
        let direct = planner.search(from: start, goal: fire, actions: Self.camp)
        XCTAssertEqual(reports["fire"]?.plan?.actions.map(\.name), ["getAxe", "chop", "light"])
        XCTAssertEqual(reports["fire"]?.plan?.totalCost, direct.plan?.totalCost)
        XCTAssertEqual(reports["fire"]?.statistics, direct.statistics)
        XCTAssertEqual(reports["already"]?.plan?.isEmpty, true)
        XCTAssertEqual(reports["never"]?.failure, .unreachable)
        XCTAssertEqual(reports["never"]?.statistics.expandedNodes, 0)
    }

    func testASearchThatIsGivenUpStopsLongBeforeItWouldHaveEnded() async {
        let scheduler = GOAPPlanScheduler<String, GOAPSearchReport<Flat>>(maxConcurrentSearches: 1)
        let problem = Self.hopeless()
        var planner = GOAPPlanner<BooleanWorldState>(maxNodes: 50_000_000)
        // Counts the planner's looks: the first, at the first state, says
        // the search has begun, and the count says how far it got.
        let looks = Shared(0)
        let began = Shared(false)
        planner.shouldStop = {
            looks.change { $0 += 1 }
            began.change { $0 = true }
            return false
        }
        scheduler.submitSearch(
            for: "guard", from: problem.start, goal: problem.goal, actions: problem.actions, planner: planner
        )
        await Self.until(began)
        XCTAssertTrue(began.now)
        scheduler.cancel(for: "guard")
        await scheduler.waitUntilIdle()
        XCTAssertLessThan(looks.now, Self.looksInAHopelessSearch / 2, "the search went on after it was given up")
        let answers = await scheduler.drainCompleted()
        XCTAssertTrue(answers.isEmpty)

        // The same when another request takes its place.
        looks.change { $0 = 0 }
        began.change { $0 = false }
        scheduler.submitSearch(
            for: "guard", revision: 1, from: problem.start, goal: problem.goal, actions: problem.actions, planner: planner
        )
        await Self.until(began)
        let start = Self.facts([0: false, 1: false, 2: false])
        scheduler.submitSearch(for: "guard", revision: 2, from: start, goal: Self.facts([2: true]), actions: Self.camp)
        await scheduler.waitUntilIdle()
        XCTAssertLessThan(looks.now, Self.looksInAHopelessSearch / 2)
        let late = await scheduler.drainCompleted()
        XCTAssertEqual(late.count, 1)
        XCTAssertEqual(late.first?.revision, 2)
        XCTAssertEqual(late.first?.output.plan?.actions.map(\.name), ["getAxe", "chop", "light"])
    }

    func testAHierarchyCanKeepItsCacheWithTheWorker() async {
        typealias Outcome = Result<GOAPHierarchicalPlan<Flat>, GOAPHierarchyError>
        let scheduler = GOAPPlanScheduler<Int, Int>(maxConcurrentSearches: 1)
        let makeFire = GOAPSubPlanner<Flat>(
            name: "makeFire", cost: 6, preconditions: Self.facts([:]), effects: Self.facts([2: true]),
            children: Self.camp.map { .primitive($0) }
        )
        let tasks: [GOAPTask<Flat>] = [.subPlanner(makeFire)]
        let start = Self.facts([0: false, 1: false, 2: false])
        let goal = Self.facts([2: true])
        for id in 0..<6 {
            scheduler.submit(for: id) { worker in
                worker.withState(startingAs: GOAPSubPlanCache<Flat>(capacity: 16)) { cache in
                    let outcome: Outcome = GOAPPlanner<BooleanWorldState>()
                        .planHierarchically(from: start, goal: goal, tasks: tasks, cache: &cache)
                    XCTAssertEqual((try? outcome.get())?.flattened.actions.map(\.name), ["getAxe", "chop", "light"])
                    return cache.statistics.hits
                }
            }
        }
        await scheduler.waitUntilIdle()
        let answers = await scheduler.drainCompleted()
        // One worker, one cache: every plan after the first found the sub-plan there.
        XCTAssertEqual(answers.map(\.output), [0, 1, 2, 3, 4, 5])
    }
}

// MARK: - A state of the worker's own

/// A state that says whether it has been unshared: `own` is no part of
/// what it is, only a mark that `unshared()` leaves and every state that
/// comes of it carries on.
private struct Stamped: WorldState {
    var bits: UInt64
    var own = false

    func satisfies(_ conditions: UInt64) -> Bool { bits & conditions == conditions }
    func applying(_ effects: UInt64) -> Stamped { Stamped(bits: bits | effects, own: own) }
    func heuristicDistance(to conditions: UInt64) -> Int { (conditions & ~bits).nonzeroBitCount }
    func unshared() -> Stamped {
        timesUnshared.change { $0 += 1 }
        return Stamped(bits: bits, own: true)
    }

    static func == (lhs: Stamped, rhs: Stamped) -> Bool { lhs.bits == rhs.bits }
    func hash(into hasher: inout Hasher) { hasher.combine(bits) }
}

/// How often a `Stamped` state has been asked for itself unshared.
private let timesUnshared = PlanSchedulerTests.Shared(0)

private typealias Stamp = BasicAction<Stamped>

extension PlanSchedulerTests {
    private static let stamps: [Stamp] = [
        Stamp(name: "one", cost: 1, preconditions: 0b000, effects: 0b001),
        Stamp(name: "two", cost: 1, preconditions: 0b001, effects: 0b010),
        Stamp(name: "three", cost: 1, preconditions: 0b011, effects: 0b100),
    ]

    func testASearchAskedForIsMadeFromTheStateUnshared() async {
        let scheduler = GOAPPlanScheduler<Int, GOAPSearchReport<Stamp>>(maxConcurrentSearches: 2)
        let start = Stamped(bits: 0)
        scheduler.submitSearch(for: 1, from: start, goal: 0b100, actions: Self.stamps)
        // One that fails says where it got to, from the unshared state as well.
        scheduler.submitSearch(for: 2, from: start, goal: 0b1000, actions: Self.stamps)
        await scheduler.waitUntilIdle()
        let reports = Dictionary(uniqueKeysWithValues: await scheduler.drainCompleted().map { ($0.id, $0.output) })

        XCTAssertEqual(reports[1]?.plan?.actions.map(\.name), ["one", "two", "three"])
        XCTAssertEqual(reports[1]?.plan?.states.map(\.own), [true, true, true, true])
        XCTAssertNil(reports[2]?.plan)
        XCTAssertEqual(reports[2]?.closest.states.allSatisfy(\.own), true)
        // The planner itself searches from the state it is given, as it is.
        let direct = GOAPPlanner<Stamped>().search(from: start, goal: 0b100, actions: Self.stamps)
        XCTAssertEqual(direct.plan?.states.map(\.own), [false, false, false, false])
        XCTAssertEqual(direct.statistics, reports[1]?.statistics)
        XCTAssertFalse(start.own)
    }

    func testAnAgentSentToAWorkerObservesTheStateUnshared() async {
        let scheduler = GOAPPlanScheduler<Int, GOAPAgentTurn<Stamp>>(maxConcurrentSearches: 1)
        let goal = GOAPGoal<Stamped>(name: "all", conditions: 0b100)
        var agent = GOAPAgent<Stamp>(goals: [goal], actions: Self.stamps)
        agent.update(observing: Stamped(bits: 0), searching: false)
        XCTAssertTrue(agent.hasUnansweredSearches)

        scheduler.submitUpdate(for: 1, of: agent, observing: Stamped(bits: 0))
        await scheduler.waitUntilIdle()
        guard let turn = await scheduler.drainCompleted().first?.output else { return XCTFail("no answer") }
        XCTAssertEqual(turn.update.started?.name, "one")
        XCTAssertEqual(turn.agent.plan?.states.map(\.own), [true, true, true, true])

        // Updated at home, the same agent plans from the state as it is.
        agent.update(observing: Stamped(bits: 0))
        XCTAssertEqual(agent.plan?.states.map(\.own), [false, false, false, false])
        XCTAssertEqual(agent.plan?.actions.map(\.name), turn.agent.plan?.actions.map(\.name))
    }

    func testTheStateIsUnsharedWhenTheWorkRunsAndNotWhenItIsAskedFor() async {
        let searches = GOAPPlanScheduler<Int, GOAPSearchReport<Stamp>>(maxConcurrentSearches: 1)
        let updates = GOAPPlanScheduler<Int, GOAPAgentTurn<Stamp>>(maxConcurrentSearches: 1)
        let go = Shared(false)
        // The one worker of each is held, so what is asked for next can only wait.
        searches.submit(for: 0) {
            Self.wait(for: go)
            return GOAPPlanner<Stamped>().search(from: Stamped(bits: 0), goal: 0, actions: Self.stamps)
        }
        var agent = GOAPAgent<Stamp>(goals: [GOAPGoal(name: "all", conditions: 0b100)], actions: Self.stamps)
        let said = agent.update(observing: Stamped(bits: 0), searching: false)
        let held = agent
        updates.submit(for: 0) {
            Self.wait(for: go)
            return GOAPAgentTurn(agent: held, update: said)
        }

        let before = timesUnshared.now
        searches.submitSearch(for: 1, from: Stamped(bits: 0), goal: 0b100, actions: Self.stamps)
        updates.submitUpdate(for: 1, of: agent, observing: Stamped(bits: 0))
        // Time enough for both to have been taken in, had there been a worker for them.
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(timesUnshared.now, before, "asking copies nothing: that is for the worker")

        go.change { $0 = true }
        await searches.waitUntilIdle()
        await updates.waitUntilIdle()
        XCTAssertEqual(timesUnshared.now, before + 2, "once for the search, once for the update")
    }
}
