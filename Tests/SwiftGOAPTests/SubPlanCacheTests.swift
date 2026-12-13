import XCTest
@testable import SwiftGOAP

/// `GOAPSubPlanCache` reuses sub-plans across hierarchical searches. Whatever
/// it hands back has to be exactly what a search without it would have found.
final class SubPlanCacheTests: XCTestCase {

    typealias Prim = BasicAction<BooleanWorldState>
    typealias Plan = GOAPHierarchicalPlan<Prim>
    typealias Cache = GOAPSubPlanCache<Prim>

    // Facts 0..7 are read by the domain; 8..15 are "noise" nothing reads.
    // 0=hasGun 1=gunLoaded 2=enemyDead 3=atCover 4=reported 5=hasAmmo
    // 6=hasKnife 7=wounded
    private static func act(_ name: String, cost: Int = 1, pre: [(Int, Bool)], eff: [(Int, Bool)]) -> Prim {
        Prim(name: name, cost: cost, preconditions: .facts(pre), effects: .facts(eff))
    }

    private let pickup = act("pickupGun", pre: [(0, false)], eff: [(0, true)])
    private let findAmmo = act("findAmmo", cost: 2, pre: [(5, false)], eff: [(5, true)])
    private let load = act("loadGun", pre: [(0, true), (1, false), (5, true)], eff: [(1, true), (5, false)])
    private let shoot = act("shoot", pre: [(0, true), (1, true)], eff: [(1, false), (2, true)])
    private let stab = act("stab", cost: 4, pre: [(6, true), (7, false)], eff: [(2, true)])
    private let takeCover = act("takeCover", pre: [(3, false)], eff: [(3, true)])
    private let bandage = act("bandage", cost: 2, pre: [(7, true)], eff: [(7, false)])
    private let radioIn = act("radioIn", pre: [(2, true)], eff: [(4, true)])

    /// "arm": the gun ends up loaded — nested inside "engage".
    private var arm: GOAPSubPlanner<Prim> {
        GOAPSubPlanner(
            name: "arm", cost: 2,
            preconditions: .facts([]),
            effects: .facts([(0, true), (1, true)]),
            children: [.primitive(pickup), .primitive(findAmmo), .primitive(load)]
        )
    }

    private var engage: GOAPSubPlanner<Prim> {
        GOAPSubPlanner(
            name: "engage", cost: 3,
            preconditions: .facts([(3, true)]),
            effects: .facts([(2, true)]),
            children: [.subPlanner(arm), .primitive(shoot), .primitive(stab), .primitive(bandage)]
        )
    }

    /// A sub-planner whose sub-goal can't be reached.
    private var impossible: GOAPSubPlanner<Prim> {
        GOAPSubPlanner(
            name: "impossible", cost: 1,
            preconditions: .facts([]),
            effects: .facts([(2, true)]),
            children: [.primitive(takeCover)]
        )
    }

    private var tasks: [GOAPTask<Prim>] {
        [.primitive(takeCover), .subPlanner(engage), .primitive(radioIn)]
    }

    private let goal = BooleanWorldState.facts([(4, true)])
    private let planner = GOAPPlanner<BooleanWorldState>()

    private func randomState<G: RandomNumberGenerator>(_ rng: inout G) -> BooleanWorldState {
        BooleanWorldState(bits: UInt64.random(in: 0...0xFFFF, using: &rng), mask: 0xFFFF)
    }

    private func masks() -> [String: UInt64] {
        let samples = (0..<16).map { BooleanWorldState(bits: UInt64($0), mask: 0xFFFF) }
        return [
            "engage": Cache.relevantMask(of: engage, sampleStates: samples),
            "arm": Cache.relevantMask(of: arm, sampleStates: samples),
        ]
    }

    /// Steps (with nested sub-plans) and states of every level.
    private func describe(_ plan: Plan) -> String {
        var out = "["
        for (i, step) in plan.steps.enumerated() {
            switch step {
            case .primitive(let a): out += a.name
            case .subPlan(let s, let inner): out += s.name + describe(inner)
            }
            out += "@\(plan.states[i + 1].bits),"
        }
        return out + "]"
    }

    private func describe(_ result: Result<Plan, GOAPHierarchyError>) -> String {
        switch result {
        case .success(let plan): return describe(plan)
        case .failure(let error): return "error: \(error)"
        }
    }

    // MARK: - Correctness

    func testRelevantMaskCoversTheSubHierarchyOnly() {
        let m = masks()
        // arm: facts 0, 1, 5. engage adds 2, 6, 7 (shoot, stab, bandage).
        XCTAssertEqual(m["arm"], 0b0010_0011)
        XCTAssertEqual(m["engage"], 0b1110_0111)
    }

    func testCachedPlansMatchUncachedOnRandomStates() {
        var rng = PropertyBasedTests.SplitMix64(state: 0x5AB9_CAC4E)
        var projected = Cache(relevantMasks: masks())
        var exact = Cache()
        for _ in 0..<2000 {
            let start = randomState(&rng)
            for recovery in [GOAPHierarchyRecovery.none, .replan(maxAttempts: 2)] {
                let plain = planner.planHierarchically(from: start, goal: goal, tasks: tasks, recovery: recovery)
                let viaProjection = planner.planHierarchically(
                    from: start, goal: goal, tasks: tasks, recovery: recovery, cache: &projected)
                let viaExact = planner.planHierarchically(
                    from: start, goal: goal, tasks: tasks, recovery: recovery, cache: &exact)
                XCTAssertEqual(describe(viaProjection), describe(plain), "start \(start.bits)")
                XCTAssertEqual(describe(viaExact), describe(plain), "start \(start.bits)")
            }
        }
        // 2 recovery modes × 8 relevant bits for "engage": at most 512 + 512
        // distinct keys for 4000 expansions, so the projection must hit.
        XCTAssertGreaterThan(projected.statistics.hitRate, 0.5)
        XCTAssertGreaterThan(projected.statistics.hitRate, exact.statistics.hitRate)
    }

    func testSecondExpansionIsAHitAndKeepsTheActualTrajectory() {
        var cache = Cache(relevantMasks: masks())
        let a = BooleanWorldState(bits: 0b0000_0000_0000_0000, mask: 0xFFFF)
        let b = BooleanWorldState(bits: 0b1010_0000_0000_0000, mask: 0xFFFF) // differs in noise only
        _ = planner.planHierarchically(from: a, goal: goal, tasks: tasks, cache: &cache)
        let misses = cache.statistics.misses
        let second = planner.planHierarchically(from: b, goal: goal, tasks: tasks, cache: &cache)
        XCTAssertEqual(cache.statistics.misses, misses)
        XCTAssertEqual(cache.statistics.hits, 1)
        guard case .success(let plan) = second else { return XCTFail("no plan \(describe(second)) vs \(describe(planner.planHierarchically(from: b, goal: goal, tasks: tasks)))") }
        // Noise bits are carried through the replayed trajectory.
        for state in plan.flattened.states { XCTAssertEqual(state.bits & 0xF000, 0xA000) }
        XCTAssertEqual(describe(second), describe(planner.planHierarchically(from: b, goal: goal, tasks: tasks)))
    }

    func testFailuresAreCachedAndShiftedToTheLevelTheyAreReusedAt() {
        var cache = Cache()
        let start = BooleanWorldState(bits: 0, mask: 0xFFFF)
        let top: [GOAPTask<Prim>] = [.subPlanner(impossible), .primitive(radioIn)]
        let first = planner.planHierarchically(from: start, goal: goal, tasks: top, cache: &cache)
        XCTAssertEqual(first.failureValue, .refinementFailed(subPlanner: "impossible", depth: 1))
        let second = planner.planHierarchically(from: start, goal: goal, tasks: top, cache: &cache)
        XCTAssertEqual(second.failureValue, first.failureValue)
        XCTAssertEqual(cache.statistics.negativeHits, 1)

        // The same sub-planner one level deeper reuses... nothing: the depth
        // budget is part of the key. With maxDepth raised by one the budget
        // matches, and the cached failure is reported at depth 2.
        let wrapper = GOAPSubPlanner<Prim>(
            name: "wrapper", cost: 1, preconditions: .facts([]), effects: .facts([(2, true)]),
            children: [.subPlanner(impossible)])
        let nested = planner.planHierarchically(
            from: start, goal: goal, tasks: [.subPlanner(wrapper), .primitive(radioIn)],
            maxDepth: 17, cache: &cache)
        XCTAssertEqual(cache.statistics.negativeHits, 2)
        let uncached = planner.planHierarchically(
            from: start, goal: goal, tasks: [.subPlanner(wrapper), .primitive(radioIn)], maxDepth: 17)
        XCTAssertEqual(nested.failureValue, uncached.failureValue)
    }

    func testInvalidateDropsStalePlans() {
        var cache = Cache()
        let start = BooleanWorldState(bits: 0b0100_0000, mask: 0xFFFF) // has a knife
        _ = planner.planHierarchically(from: start, goal: goal, tasks: tasks, cache: &cache)

        // "engage" changes under the same name: only the knife is left.
        let changed = GOAPSubPlanner<Prim>(
            name: "engage", cost: 3, preconditions: .facts([(3, true)]), effects: .facts([(2, true)]),
            children: [.primitive(stab)])
        let newTasks: [GOAPTask<Prim>] = [.primitive(takeCover), .subPlanner(changed), .primitive(radioIn)]
        let fresh = planner.planHierarchically(from: start, goal: goal, tasks: newTasks)

        let stale = planner.planHierarchically(from: start, goal: goal, tasks: newTasks, cache: &cache)
        // Documented: without invalidate() the old expansion is reused.
        XCTAssertNotEqual(describe(stale), describe(fresh))
        cache.invalidate()
        let afterInvalidate = planner.planHierarchically(from: start, goal: goal, tasks: newTasks, cache: &cache)
        XCTAssertEqual(describe(afterInvalidate), describe(fresh))
        XCTAssertEqual(cache.statistics.invalidations, 1)
    }

    func testCapacityIsRespected() {
        var cache = Cache(capacity: 4)
        var rng = PropertyBasedTests.SplitMix64(state: 0xCA9AC17)
        for _ in 0..<200 {
            let start = randomState(&rng)
            let cached = planner.planHierarchically(from: start, goal: goal, tasks: tasks, cache: &cache)
            XCTAssertLessThanOrEqual(cache.count, 4)
            // Evicting must never cost correctness.
            XCTAssertEqual(describe(cached), describe(planner.planHierarchically(from: start, goal: goal, tasks: tasks)))
        }
        XCTAssertGreaterThan(cache.statistics.evictions, 0)
    }

    func testCapacityOfZeroKeepsNothingAndStillPlans() {
        var cache = Cache(capacity: 0)
        let start = BooleanWorldState(bits: 0, mask: 0xFFFF)
        for _ in 0..<3 {
            let cached = planner.planHierarchically(from: start, goal: goal, tasks: tasks, cache: &cache)
            XCTAssertEqual(describe(cached), describe(planner.planHierarchically(from: start, goal: goal, tasks: tasks)))
        }
        XCTAssertEqual(cache.count, 0)
        XCTAssertEqual(cache.statistics.hits, 0)
        XCTAssertGreaterThan(cache.statistics.misses, 0)
    }

    // MARK: - Failures that name a level

    func testCachedDepthFailureIsReportedAtTheLevelItIsReusedAt() {
        // "outer" cannot expand "inner" with one level to spare. Found at
        // level 1, the failure names level 2; reused under "wrapper", one
        // level further down, it has to name level 3.
        let leaf = Self.act("leaf", pre: [(0, false)], eff: [(0, true)])
        let inner = GOAPSubPlanner<Prim>(
            name: "inner", preconditions: .facts([]), effects: .facts([(0, true)]),
            children: [.primitive(leaf)])
        let outer = GOAPSubPlanner<Prim>(
            name: "outer", preconditions: .facts([]), effects: .facts([(0, true)]),
            children: [.subPlanner(inner)])
        let wrapper = GOAPSubPlanner<Prim>(
            name: "wrapper", preconditions: .facts([]), effects: .facts([(0, true)]),
            children: [.subPlanner(outer)])
        let start = BooleanWorldState.facts([(0, false)])
        let reach = BooleanWorldState.facts([(0, true)])

        var cache = Cache()
        let first = planner.planHierarchically(
            from: start, goal: reach, tasks: [.subPlanner(outer)], maxDepth: 1, cache: &cache)
        XCTAssertEqual(first.failureValue, .depthExceeded(subPlanner: "inner", depth: 2))

        let nested = planner.planHierarchically(
            from: start, goal: reach, tasks: [.subPlanner(wrapper)], maxDepth: 2, cache: &cache)
        XCTAssertEqual(cache.statistics.negativeHits, 1)
        XCTAssertEqual(nested.failureValue, .depthExceeded(subPlanner: "inner", depth: 3))
        XCTAssertEqual(
            nested.failureValue,
            planner.planHierarchically(from: start, goal: reach, tasks: [.subPlanner(wrapper)], maxDepth: 2).failureValue
        )
    }

    func testEveryFailureThatNamesALevelIsShifted() {
        XCTAssertEqual(
            Cache.shift(.refinementFailed(subPlanner: "s", depth: 1), by: 2), .refinementFailed(subPlanner: "s", depth: 3))
        XCTAssertEqual(Cache.shift(.inconsistent(after: "s", depth: 1), by: 2), .inconsistent(after: "s", depth: 3))
        XCTAssertEqual(
            Cache.shift(.nodeLimitReached(subPlanner: "s", depth: 4), by: -1), .nodeLimitReached(subPlanner: "s", depth: 3))
        XCTAssertEqual(Cache.shift(.depthExceeded(subPlanner: "s", depth: 2), by: 1), .depthExceeded(subPlanner: "s", depth: 3))
        XCTAssertEqual(Cache.shift(.noPlan, by: 5), .noPlan)
    }

    // MARK: - Choosing between goals

    func testGoalsShareTheCache() throws {
        let report = GOAPGoal<BooleanWorldState>(name: "report", conditions: goal, priority: 5)
        let kill = GOAPGoal<BooleanWorldState>(name: "kill", conditions: .facts([(2, true)]), priority: 9)
        let start = BooleanWorldState(bits: 0, mask: 0xFFFF)

        for strategy in [GoalSelectionStrategy.priority, .maxUtility] {
            var cache = Cache(relevantMasks: masks())
            let cached = try planner.planHierarchically(
                from: start, goals: [report, kill], tasks: tasks, selectingBy: strategy, cache: &cache).get()
            let plain = try planner.planHierarchically(
                from: start, goals: [report, kill], tasks: tasks, selectingBy: strategy).get()
            XCTAssertEqual(cached.goal.name, plain.goal.name, "\(strategy)")
            XCTAssertEqual(describe(cached.plan), describe(plain.plan), "\(strategy)")
            if strategy == .maxUtility {
                // Both goals go through "engage" from the same state.
                XCTAssertGreaterThan(cache.statistics.hits, 0)
            }
        }
    }

    // MARK: - The cache is a value

    func testCopyStartsWithTheSameEntriesAndGoesItsOwnWay() {
        var original = Cache(relevantMasks: masks())
        let known = BooleanWorldState(bits: 0, mask: 0xFFFF)
        _ = planner.planHierarchically(from: known, goal: goal, tasks: tasks, cache: &original)
        let entries = original.count
        XCTAssertGreaterThan(entries, 0)

        // The copy answers from what the original had found…
        var copy = original
        let misses = copy.statistics.misses
        _ = planner.planHierarchically(from: known, goal: goal, tasks: tasks, cache: &copy)
        XCTAssertEqual(copy.statistics.misses, misses)

        // …and what it learns or forgets afterwards stays with it.
        _ = planner.planHierarchically(
            from: BooleanWorldState(bits: 0b1000_0000, mask: 0xFFFF), goal: goal, tasks: tasks, cache: &copy)
        XCTAssertGreaterThan(copy.count, entries)
        XCTAssertEqual(original.count, entries)
        copy.invalidate()
        XCTAssertEqual(copy.count, 0)
        XCTAssertEqual(original.count, entries)
    }

    func testCachesKeptApartGiveTheSameAnswers() {
        // One cache per worker is how the cache is meant to be used where
        // planning runs in parallel; each has to be right by itself.
        var rng = PropertyBasedTests.SplitMix64(state: 0x7EA7)
        let starts = (0..<256).map { _ in randomState(&rng) }
        var workers = (0..<4).map { _ in Cache(relevantMasks: masks()) }
        for (i, start) in starts.enumerated() {
            let expected = describe(planner.planHierarchically(from: start, goal: goal, tasks: tasks))
            let got = planner.planHierarchically(from: start, goal: goal, tasks: tasks, cache: &workers[i % 4])
            XCTAssertEqual(describe(got), expected, "start \(start.bits)")
        }
        XCTAssertTrue(workers.allSatisfy { $0.statistics.hits > 0 })
    }

    func testPlanningWithoutACacheLeavesNoTrace() {
        // The placeholder the planner uses when no cache is given is never
        // looked into and never stored to.
        var off = Cache.off
        let start = BooleanWorldState(bits: 0, mask: 0xFFFF)
        let through = planner.planHierarchically(from: start, goal: goal, tasks: tasks, cache: &off)
        XCTAssertEqual(describe(through), describe(planner.planHierarchically(from: start, goal: goal, tasks: tasks)))
        XCTAssertEqual(off.statistics, Cache.Statistics())
        XCTAssertEqual(off.count, 0)
    }

    // MARK: - Cost found by expansion

    func testExpandedCostPlansTheSameWithACache() {
        // `withExpandedCost` runs its own searches, outside the cache; the
        // expansion that follows still goes through it.
        let costed = engage.withExpandedCost(using: planner, maxDepth: 15)
        let costedTasks: [GOAPTask<Prim>] = [.primitive(takeCover), .subPlanner(costed), .primitive(radioIn)]
        var cache = Cache(relevantMasks: masks())
        var rng = PropertyBasedTests.SplitMix64(state: 0xC057)
        for _ in 0..<200 {
            let start = randomState(&rng)
            XCTAssertEqual(
                describe(planner.planHierarchically(from: start, goal: goal, tasks: costedTasks, cache: &cache)),
                describe(planner.planHierarchically(from: start, goal: goal, tasks: costedTasks)),
                "start \(start.bits)"
            )
        }
        XCTAssertGreaterThan(cache.statistics.hitRate, 0.5)
    }
}

private extension Result {
    var failureValue: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
