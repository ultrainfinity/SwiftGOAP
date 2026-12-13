import XCTest
@testable import SwiftGOAP

/// What a soldier knows: what the tasks read, and things of his own that
/// they do not.
private enum Soldier: Int, RichFact {
    case hasGun, gunLoaded, enemyDead, atCover, reported, hasKnife, wounded
    case ammo
    // Nothing reads these.
    case hungry, tired, coins, morale, name

    var kind: FactKind {
        switch self {
        case .ammo, .coins, .morale: return .number
        case .name: return .text
        default: return .bool
        }
    }

    static let schema = RichSchema<Soldier>()
}

/// `GOAPSubPlanCache` keyed by the facts a sub-hierarchy reads or writes,
/// over a `RichWorldState`: the counterpart of the mask tests in
/// `SubPlanCacheTests`.
final class RichSubPlanCacheTests: XCTestCase {

    private typealias State = RichWorldState<Soldier>
    private typealias Prim = BasicAction<State>
    private typealias Plan = GOAPHierarchicalPlan<Prim>
    private typealias Cache = GOAPSubPlanCache<Prim>

    private let pickup = Prim(name: "pickupGun", preconditions: [.hasGun: false], effects: [.hasGun: true])
    private let findAmmo = Prim(name: "findAmmo", cost: 2, preconditions: [.ammo: .atMost(0)], effects: [.ammo: .add(2)])
    private let load = Prim(
        name: "loadGun",
        preconditions: [.hasGun: true, .gunLoaded: false, .ammo: .atLeast(1)],
        effects: [.gunLoaded: true, .ammo: .subtract(1)]
    )
    private let shoot = Prim(
        name: "shoot", preconditions: [.hasGun: true, .gunLoaded: true], effects: [.gunLoaded: false, .enemyDead: true]
    )
    private let stab = Prim(name: "stab", cost: 4, preconditions: [.hasKnife: true, .wounded: false], effects: [.enemyDead: true])
    private let takeCover = Prim(name: "takeCover", preconditions: [.atCover: false], effects: [.atCover: true])
    private let bandage = Prim(name: "bandage", cost: 2, preconditions: [.wounded: true], effects: [.wounded: false])
    private let radioIn = Prim(name: "radioIn", preconditions: [.enemyDead: true], effects: [.reported: true])

    /// "arm": the gun ends up loaded — nested inside "engage".
    private var arm: GOAPSubPlanner<Prim> {
        GOAPSubPlanner(
            name: "arm", cost: 2, preconditions: [:], effects: [.hasGun: true, .gunLoaded: true],
            children: [.primitive(pickup), .primitive(findAmmo), .primitive(load)]
        )
    }

    private var engage: GOAPSubPlanner<Prim> {
        GOAPSubPlanner(
            name: "engage", cost: 3, preconditions: [.atCover: true], effects: [.enemyDead: true],
            children: [.subPlanner(arm), .primitive(shoot), .primitive(stab), .primitive(bandage)]
        )
    }

    private var tasks: [GOAPTask<Prim>] {
        [.primitive(takeCover), .subPlanner(engage), .primitive(radioIn)]
    }

    private let goal: RichConditions<Soldier> = [.reported: true]
    private let planner = GOAPPlanner<State>()

    private static let read: [Soldier] = [.hasGun, .gunLoaded, .enemyDead, .atCover, .reported, .hasKnife, .wounded]

    /// A soldier in any of the situations the tasks tell apart, with coins,
    /// morale and a name of his own.
    private func soldier<G: RandomNumberGenerator>(_ generator: inout G) -> State {
        var state: State = [
            .ammo: .integer(Int.random(in: 0...2, using: &generator)),
            .hungry: .bool(Bool.random(using: &generator)),
            .tired: .bool(Bool.random(using: &generator)),
            .coins: .integer(Int.random(in: 0..<1000, using: &generator)),
            .morale: .real(Double(Int.random(in: 0..<100, using: &generator)) / 4),
            .name: .text("soldier \(Int.random(in: 0..<10_000, using: &generator))"),
        ]
        for fact in Self.read { state[fact] = .bool(Bool.random(using: &generator)) }
        return state
    }

    private var sample: State {
        var state: State = [.ammo: 0]
        for fact in Self.read { state[fact] = false }
        return state
    }

    private func relevant() -> [String: Set<Soldier>] {
        [
            "engage": Cache.relevantFacts(of: engage, sampleStates: [sample]),
            "arm": Cache.relevantFacts(of: arm, sampleStates: [sample]),
        ]
    }

    /// The steps of every level, by name.
    private func describe(_ plan: Plan) -> String {
        "[" + plan.steps.map { step -> String in
            switch step {
            case .primitive(let action): return action.name
            case .subPlan(let subPlanner, let inner): return subPlanner.name + describe(inner)
            }
        }.joined(separator: ",") + "]"
    }

    private func describe(_ result: Result<Plan, GOAPHierarchyError>) -> String {
        switch result {
        case .success(let plan): return describe(plan)
        case .failure(let error): return "error: \(error)"
        }
    }

    private func assertSame(
        _ cached: Result<Plan, GOAPHierarchyError>, _ plain: Result<Plan, GOAPHierarchyError>, _ what: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(describe(cached), describe(plain), what, file: file, line: line)
        XCTAssertEqual(try? cached.get().states, try? plain.get().states, what, file: file, line: line)
        XCTAssertEqual(try? cached.get().flattened.states, try? plain.get().flattened.states, what, file: file, line: line)
    }

    // MARK: - Which facts

    func testRelevantFactsCoverTheSubHierarchyOnly() {
        let facts = relevant()
        XCTAssertEqual(facts["arm"], [.hasGun, .gunLoaded, .ammo])
        XCTAssertEqual(facts["engage"], [.hasGun, .gunLoaded, .ammo, .enemyDead, .hasKnife, .wounded])
    }

    func testFactsWorkedOutFromNoSamplesAreEveryFact() {
        XCTAssertEqual(Cache.relevantFacts(of: engage, sampleStates: []), Set(Soldier.allCases))
        XCTAssertEqual(Cache.relevantFacts(of: engage, sampleStates: [], extra: [.coins]), Set(Soldier.allCases))
    }

    func testExtraFactsAreAdded() {
        XCTAssertEqual(
            Cache.relevantFacts(of: arm, sampleStates: [sample], extra: [.morale, .name]),
            [.hasGun, .gunLoaded, .ammo, .morale, .name]
        )
    }

    func testASubGoalWrittenByHandAddsTheFactsItNames() {
        // Nothing among the children touches `atCover`; the sub-goal asks
        // for it, so a state's answer to it decides whether there is a plan.
        let hide = GOAPSubPlanner<Prim>(
            name: "hide", preconditions: [:], effects: [.reported: true],
            children: [.primitive(radioIn)],
            subGoal: { _ in [.reported: true, .atCover: true] })
        XCTAssertEqual(Cache.relevantFacts(of: hide, sampleStates: [sample]), [.enemyDead, .reported, .atCover])
    }

    func testEverySampleIsAsked() {
        // The children depend on the state, so one sample shows one set of
        // them.
        let adapt = GOAPSubPlanner<Prim>(
            name: "adapt", preconditions: [:], effects: [.enemyDead: true],
            childrenFor: { [stab, shoot] state in
                state.bool(.wounded) == true ? [.primitive(shoot)] : [.primitive(stab)]
            })
        var hurt = sample
        hurt[.wounded] = true
        XCTAssertEqual(
            Cache.relevantFacts(of: adapt, sampleStates: [sample]), [.enemyDead, .hasKnife, .wounded])
        XCTAssertEqual(
            Cache.relevantFacts(of: adapt, sampleStates: [sample, hurt]),
            [.enemyDead, .hasKnife, .wounded, .hasGun, .gunLoaded])
        XCTAssertEqual(
            Cache.relevantFacts(of: adapt, sampleStates: [hurt, sample]),
            [.enemyDead, .hasKnife, .wounded, .hasGun, .gunLoaded])
    }

    func testANestedSubPlannersOwnConditionsCount() {
        // "inner" may only be used when hungry, and changes morale; none of
        // its children says either.
        let inner = GOAPSubPlanner<Prim>(
            name: "inner", preconditions: [.hungry: true], effects: [.atCover: true, .tired: true],
            children: [.primitive(takeCover)],
            subGoal: { _ in [.atCover: true] })
        let outer = GOAPSubPlanner<Prim>(
            name: "outer", preconditions: [:], effects: [.atCover: true],
            children: [.subPlanner(inner)])
        XCTAssertEqual(Cache.relevantFacts(of: outer, sampleStates: [sample]), [.atCover, .hungry, .tired])
    }

    // MARK: - The same plans

    func testCachedPlansMatchUncachedOnRandomStates() {
        var generator = PropertyBasedTests.SplitMix64(state: 0x51C4_CAC4E)
        var byFacts = Cache(relevantFacts: relevant())
        var exact = Cache()
        for round in 0..<1500 {
            let start = soldier(&generator)
            for recovery in [GOAPHierarchyRecovery.none, .replan(maxAttempts: 2)] {
                let plain = planner.planHierarchically(from: start, goal: goal, tasks: tasks, recovery: recovery)
                let viaFacts = planner.planHierarchically(
                    from: start, goal: goal, tasks: tasks, recovery: recovery, cache: &byFacts)
                let viaExact = planner.planHierarchically(
                    from: start, goal: goal, tasks: tasks, recovery: recovery, cache: &exact)
                assertSame(viaFacts, plain, "round \(round), \(recovery)")
                assertSame(viaExact, plain, "round \(round), \(recovery)")
            }
        }
        // Five flags and three amounts of ammunition for "engage": a few
        // hundred keys for thousands of expansions. No two soldiers share a
        // name, so the whole state never recurs.
        XCTAssertGreaterThan(byFacts.statistics.hitRate, 0.8)
        XCTAssertEqual(byFacts.statistics.rejections, 0)
        XCTAssertLessThan(exact.statistics.hitRate, 0.05)
    }

    func testAPlanFromTheCacheKeepsWhatTheSoldierKnows() throws {
        var cache = Cache(relevantFacts: relevant())
        var first = sample
        first[.atCover] = true
        first[.coins] = 5
        first[.name] = "Ada"
        var second = first
        second[.coins] = 70
        second[.name] = "Bob"
        second[.hungry] = true

        _ = planner.planHierarchically(from: first, goal: goal, tasks: tasks, cache: &cache)
        let hitsBefore = cache.statistics.hits
        let plan = try planner.planHierarchically(from: second, goal: goal, tasks: tasks, cache: &cache).get()
        XCTAssertGreaterThan(cache.statistics.hits, hitsBefore)
        XCTAssertEqual(plan.flattened.actions.map(\.name), ["pickupGun", "findAmmo", "loadGun", "shoot", "radioIn"])
        // The trajectory is the second soldier's own, not the cached one.
        for state in plan.flattened.states {
            XCTAssertEqual(state[.coins], 70)
            XCTAssertEqual(state[.name], "Bob")
            XCTAssertEqual(state[.hungry], true)
        }
        XCTAssertEqual(plan.flattened.states.last?[.ammo], 1)
    }

    func testASubPlannerThatIsNotNamedIsKeyedByTheWholeState() {
        var cache = Cache(relevantFacts: ["arm": relevant()["arm"]!])
        var start = sample
        start[.atCover] = true
        var other = start
        other[.coins] = 9
        for state in [start, other, start, other] {
            assertSame(
                planner.planHierarchically(from: state, goal: goal, tasks: tasks, cache: &cache),
                planner.planHierarchically(from: state, goal: goal, tasks: tasks), "\(state.values)"
            )
        }
        // "engage" has an entry for each of the two states and is found on
        // their second visits; "arm", inside it, is shared by both on the
        // first.
        XCTAssertEqual(cache.statistics.hits, 3)
        XCTAssertEqual(cache.count, 3)
    }

    // MARK: - Numbers

    func testANumberInTheSetIsPartOfTheKeyAndOneLeftOutIsNot() throws {
        // "earn" asks for one coin more than there is; how many there are
        // does not change how to get one.
        let work = Prim(name: "work", preconditions: [.tired: false], effects: [.coins: .add(1), .tired: true])
        let rest = Prim(name: "rest", preconditions: [.tired: true], effects: [.tired: false])
        let earn = GOAPSubPlanner<Prim>(
            name: "earn", preconditions: [:], effects: [.coins: .add(1)],
            children: [.primitive(work), .primitive(rest)])
        let top: [GOAPTask<Prim>] = [.subPlanner(earn)]
        let found = Cache.relevantFacts(of: earn, sampleStates: [[.coins: 0, .tired: false]])
        XCTAssertEqual(found, [.coins, .tired])

        let soldiers: [(coins: Int, tired: Bool)] = [(3, false), (10, false), (10, true), (-4, true), (7, false)]
        func run(_ cache: inout Cache) throws {
            for (coins, tired) in soldiers {
                let start: State = [.coins: .integer(coins), .tired: .bool(tired), .name: .text("soldier \(coins)")]
                let wanted: RichConditions<Soldier> = [.coins: .atLeast(Double(coins + 1))]
                let cached = planner.planHierarchically(from: start, goal: wanted, tasks: top, cache: &cache)
                assertSame(cached, planner.planHierarchically(from: start, goal: wanted, tasks: top), "coins \(coins)")
                XCTAssertEqual(try cached.get().states.last?[.coins], .integer(coins + 1))
                XCTAssertEqual(try cached.get().states.last?[.name], .text("soldier \(coins)"))
            }
        }

        // As worked out: the amount is in the key, and no two of the five
        // soldiers have both the amount and the tiredness in common.
        var withCoins = Cache(relevantFacts: ["earn": found])
        try run(&withCoins)
        XCTAssertEqual(withCoins.statistics.hits, 0)
        XCTAssertEqual(withCoins.count, 5)

        // The amount is only ever added to: left out, tiredness alone is
        // the key, and the steps are replayed on each soldier's own coins.
        var withoutCoins = Cache(relevantFacts: ["earn": found.subtracting([.coins])])
        try run(&withoutCoins)
        XCTAssertEqual(withoutCoins.statistics.hits, 3, "two keys for five soldiers")
        XCTAssertEqual(withoutCoins.statistics.rejections, 0)
    }

    func testANumberThatAPreconditionReadsCannotBeLeftOut() throws {
        // Ammunition is only added to and subtracted from, and loading needs
        // one round: with it out of the key, a soldier who has rounds is
        // handed the steps of one who had to scrounge some. Those steps can
        // be carried out, so nothing rejects them.
        let scrounge = Prim(name: "scrounge", cost: 2, preconditions: [:], effects: [.ammo: .add(2)])
        let stock = GOAPSubPlanner<Prim>(
            name: "stock", cost: 2, preconditions: [:], effects: [.gunLoaded: true],
            children: [.primitive(scrounge), .primitive(load)])
        let top: [GOAPTask<Prim>] = [.subPlanner(stock)]
        let armed: RichConditions<Soldier> = [.gunLoaded: true]
        var empty = sample
        empty[.hasGun] = true
        var supplied = empty
        supplied[.ammo] = 3
        let found = Cache.relevantFacts(of: stock, sampleStates: [sample])
        XCTAssertEqual(found, [.hasGun, .gunLoaded, .ammo])

        var careless = Cache(relevantFacts: ["stock": found.subtracting([.ammo])])
        _ = planner.planHierarchically(from: empty, goal: armed, tasks: top, cache: &careless)
        let wrong = try planner.planHierarchically(from: supplied, goal: armed, tasks: top, cache: &careless).get()
        let right = try planner.planHierarchically(from: supplied, goal: armed, tasks: top).get()
        XCTAssertEqual(right.flattened.actions.map(\.name), ["loadGun"])
        XCTAssertEqual(wrong.flattened.actions.map(\.name), ["scrounge", "loadGun"], "a plan that works and is not the one")
        XCTAssertEqual(careless.statistics.rejections, 0)

        // As worked out, the amount is in the key.
        var careful = Cache(relevantFacts: ["stock": found])
        _ = planner.planHierarchically(from: empty, goal: armed, tasks: top, cache: &careful)
        assertSame(
            planner.planHierarchically(from: supplied, goal: armed, tasks: top, cache: &careful), .success(right), "supplied")
        XCTAssertEqual(careful.statistics.hits, 0)
    }

    // MARK: - A set that leaves out too much

    func testSubGoalChosenByAFactOutsideTheSetIsNotAnsweredWithTheWrongPlan() {
        // `hungry` decides what "pick" has to reach, and no child reads or
        // writes it, so the set worked out from the children leaves it out.
        // The cached steps reach the other sub-goal; they are caught on
        // replay and the sub-planner is searched for again.
        let toGun = Prim(name: "toGun", preconditions: [:], effects: [.hasGun: true, .reported: true])
        let toKnife = Prim(name: "toKnife", preconditions: [:], effects: [.hasKnife: true, .reported: true])
        let pick = GOAPSubPlanner<Prim>(
            name: "pick", preconditions: [:], effects: [.reported: true],
            children: [.primitive(toGun), .primitive(toKnife)],
            subGoal: { $0.bool(.hungry) == true ? [.hasGun: true] : [.hasKnife: true] })
        let hungry: State = [.hungry: true]
        let fed: State = [.hungry: false]
        let found = Cache.relevantFacts(of: pick, sampleStates: [hungry, fed])
        XCTAssertEqual(found, [.hasGun, .hasKnife, .reported], "hungry is read by the closure only")

        let top: [GOAPTask<Prim>] = [.subPlanner(pick)]
        var cache = Cache(relevantFacts: ["pick": found])
        for start in [hungry, fed, hungry, fed] {
            assertSame(
                planner.planHierarchically(from: start, goal: goal, tasks: top, cache: &cache),
                planner.planHierarchically(from: start, goal: goal, tasks: top), "\(start.values)"
            )
        }
        XCTAssertEqual(cache.statistics.rejections, 3)
        XCTAssertEqual(cache.statistics.hits, 0)

        // With the fact added by hand the two states have entries of their own.
        let widened = Cache.relevantFacts(of: pick, sampleStates: [hungry, fed], extra: [.hungry])
        var wider = Cache(relevantFacts: ["pick": widened])
        for start in [hungry, fed, hungry, fed] {
            assertSame(
                planner.planHierarchically(from: start, goal: goal, tasks: top, cache: &wider),
                planner.planHierarchically(from: start, goal: goal, tasks: top), "\(start.values)"
            )
        }
        XCTAssertEqual(wider.statistics.rejections, 0)
        XCTAssertEqual(wider.statistics.hits, 2)
    }

    // MARK: - Part of a state

    func testKeepingSomeFactsForgetsTheOthers() {
        let state: State = [.hasGun: true, .wounded: false, .ammo: 2, .coins: 7, .morale: 0.5, .name: "Ada"]
        let kept = state.keeping(RichSelection([.hasGun, .ammo, .name, .tired]))
        XCTAssertEqual(kept.values, [.hasGun: true, .ammo: 2, .name: "Ada"])
        XCTAssertEqual(kept, [.hasGun: true, .ammo: 2, .name: "Ada"])
        XCTAssertEqual(kept.hashValue, State([.hasGun: true, .ammo: 2, .name: "Ada"]).hashValue)
        XCTAssertEqual(state.values.count, 6, "the state it was taken from is as it was")

        XCTAssertEqual(state.keeping(RichSelection([])), State())
        XCTAssertEqual(state.keeping(RichSelection([])).hashValue, State().hashValue)
        XCTAssertEqual(state.keeping(RichSelection(Set(Soldier.allCases))), state)
        // Nothing in storage is forgotten: the storage is shared, not copied.
        let flagsOnly = state.keeping(RichSelection(Set(Soldier.allCases).subtracting([.wounded, .hungry])))
        XCTAssertTrue(flagsOnly.storage.buffer === state.storage.buffer)
        XCTAssertNil(flagsOnly[.wounded])
        XCTAssertEqual(flagsOnly[.coins], 7)
    }
}
