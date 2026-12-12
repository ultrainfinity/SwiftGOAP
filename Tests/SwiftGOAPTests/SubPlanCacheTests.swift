import XCTest
import Dispatch
@testable import SwiftGOAP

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
        var rng = SystemRandomNumberGenerator()
        let projected = Cache(relevantMasks: masks())
        let exact = Cache()
        for _ in 0..<2000 {
            let start = randomState(&rng)
            for recovery in [GOAPHierarchyRecovery.none, .replan(maxAttempts: 2)] {
                let plain = planner.planHierarchically(from: start, goal: goal, tasks: tasks, recovery: recovery)
                let viaProjection = planner.planHierarchically(
                    from: start, goal: goal, tasks: tasks, recovery: recovery, cache: projected)
                let viaExact = planner.planHierarchically(
                    from: start, goal: goal, tasks: tasks, recovery: recovery, cache: exact)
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
        let cache = Cache(relevantMasks: masks())
        let a = BooleanWorldState(bits: 0b0000_0000_0000_0000, mask: 0xFFFF)
        let b = BooleanWorldState(bits: 0b1010_0000_0000_0000, mask: 0xFFFF) // differs in noise only
        _ = planner.planHierarchically(from: a, goal: goal, tasks: tasks, cache: cache)
        let misses = cache.statistics.misses
        let second = planner.planHierarchically(from: b, goal: goal, tasks: tasks, cache: cache)
        XCTAssertEqual(cache.statistics.misses, misses)
        XCTAssertEqual(cache.statistics.hits, 1)
        guard case .success(let plan) = second else { return XCTFail("no plan \(describe(second)) vs \(describe(planner.planHierarchically(from: b, goal: goal, tasks: tasks)))") }
        // Noise bits are carried through the replayed trajectory.
        for state in plan.flattened.states { XCTAssertEqual(state.bits & 0xF000, 0xA000) }
        XCTAssertEqual(describe(second), describe(planner.planHierarchically(from: b, goal: goal, tasks: tasks)))
    }

    func testFailuresAreCachedAndShiftedToTheLevelTheyAreReusedAt() {
        let cache = Cache()
        let start = BooleanWorldState(bits: 0, mask: 0xFFFF)
        let top: [GOAPTask<Prim>] = [.subPlanner(impossible), .primitive(radioIn)]
        let first = planner.planHierarchically(from: start, goal: goal, tasks: top, cache: cache)
        XCTAssertEqual(first.failureValue, .refinementFailed(subPlanner: "impossible", depth: 1))
        let second = planner.planHierarchically(from: start, goal: goal, tasks: top, cache: cache)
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
            maxDepth: 17, cache: cache)
        XCTAssertEqual(cache.statistics.negativeHits, 2)
        let uncached = planner.planHierarchically(
            from: start, goal: goal, tasks: [.subPlanner(wrapper), .primitive(radioIn)], maxDepth: 17)
        XCTAssertEqual(nested.failureValue, uncached.failureValue)
    }

    func testInvalidateDropsStalePlans() {
        let cache = Cache()
        let start = BooleanWorldState(bits: 0b0100_0000, mask: 0xFFFF) // has a knife
        _ = planner.planHierarchically(from: start, goal: goal, tasks: tasks, cache: cache)

        // "engage" changes under the same name: only the knife is left.
        let changed = GOAPSubPlanner<Prim>(
            name: "engage", cost: 3, preconditions: .facts([(3, true)]), effects: .facts([(2, true)]),
            children: [.primitive(stab)])
        let newTasks: [GOAPTask<Prim>] = [.primitive(takeCover), .subPlanner(changed), .primitive(radioIn)]
        let fresh = planner.planHierarchically(from: start, goal: goal, tasks: newTasks)

        let stale = planner.planHierarchically(from: start, goal: goal, tasks: newTasks, cache: cache)
        // Documented: without invalidate() the old expansion is reused.
        XCTAssertNotEqual(describe(stale), describe(fresh))
        cache.invalidate()
        let afterInvalidate = planner.planHierarchically(from: start, goal: goal, tasks: newTasks, cache: cache)
        XCTAssertEqual(describe(afterInvalidate), describe(fresh))
        XCTAssertEqual(cache.statistics.invalidations, 1)
    }

    func testCapacityIsRespected() {
        let cache = Cache(capacity: 4)
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            _ = planner.planHierarchically(from: randomState(&rng), goal: goal, tasks: tasks, cache: cache)
            XCTAssertLessThanOrEqual(cache.count, 4)
        }
        XCTAssertGreaterThan(cache.statistics.evictions, 0)
        XCTAssertEqual(Cache(capacity: 0).count, 0)
    }

    func testExpandedCostWithCacheMatchesAndWarmsTheExpansion() {
        let cache = Cache(relevantMasks: masks())
        let costed = engage.withExpandedCost(using: planner, maxDepth: 15, cache: cache)
        let plainCosted = engage.withExpandedCost(using: planner, maxDepth: 15)
        let t1: [GOAPTask<Prim>] = [.primitive(takeCover), .subPlanner(costed), .primitive(radioIn)]
        let t2: [GOAPTask<Prim>] = [.primitive(takeCover), .subPlanner(plainCosted), .primitive(radioIn)]
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            let start = randomState(&rng)
            XCTAssertEqual(costed.cost(in: start), plainCosted.cost(in: start))
            XCTAssertEqual(
                describe(planner.planHierarchically(from: start, goal: goal, tasks: t1, maxDepth: 16, cache: cache)),
                describe(planner.planHierarchically(from: start, goal: goal, tasks: t2, maxDepth: 16)))
        }
        XCTAssertGreaterThan(cache.statistics.hitRate, 0.8)
    }

    func testSharedBetweenThreads() {
        // Local copies, declared before any closure uses them: older compilers
        // reject a closure that captures a name declared later in the scope.
        let planner = self.planner, tasks = self.tasks, goal = self.goal
        let cache = Cache(relevantMasks: masks())
        let starts = (0..<256).map { BooleanWorldState(bits: UInt64($0) * 0x0101, mask: 0xFFFF) }
        let expected = starts.map { describe(planner.planHierarchically(from: $0, goal: goal, tasks: tasks)) }
        let results = UnsafeMutableBufferPointer<String>.allocate(capacity: starts.count * 4)
        results.initialize(repeating: "")
        defer { results.deallocate() }
        DispatchQueue.concurrentPerform(iterations: 4) { worker in
            for (i, start) in starts.enumerated() {
                results[worker * starts.count + i] = describe(
                    planner.planHierarchically(from: start, goal: goal, tasks: tasks, cache: cache))
            }
        }
        for worker in 0..<4 {
            for i in starts.indices { XCTAssertEqual(results[worker * starts.count + i], expected[i]) }
        }
    }
}

private extension Result {
    var failureValue: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
