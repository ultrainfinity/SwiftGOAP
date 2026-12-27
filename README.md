# SwiftGOAP

[![CI](https://github.com/ultrainfinity/SwiftGOAP/actions/workflows/ci.yml/badge.svg)](https://github.com/ultrainfinity/SwiftGOAP/actions/workflows/ci.yml)

Goal-Oriented Action Planning for Swift. Pure Swift, zero dependencies, cross-platform, Sendable-ready.

## What is GOAP?

GOAP (Goal-Oriented Action Planning) is an AI planning technique introduced by Jeff Orkin for *F.E.A.R.* You describe the world as a set of facts, your agent's goals as facts that should become true, and your agent's actions as preconditions plus effects. The planner then runs A\* search over world states to find the cheapest sequence of actions that takes the agent from "now" to "goal" — automatically, at runtime.

That means you can change the world, add new actions, or shift the agent's goals, and behaviour adapts without rewriting branching logic. It is the antithesis of a hand-authored finite-state machine.

## Features

- **Pure Swift, zero dependencies.** No UIKit, SpriteKit, GameplayKit, or Foundation.
- **Cross-platform.** Works on iOS, macOS, tvOS, watchOS, and Linux.
- **Sendable everywhere.** All public types conform to `Sendable` — ready for Swift 6 strict concurrency.
- **Two world-state representations.**
  - `BooleanWorldState` — 64 boolean facts in a single `UInt64`. O(1) compares, O(1) updates, ideal for performance-critical agents.
  - `RichWorldState<Fact>` — booleans, numbers and strings over a list of facts you declare as an enum, with numeric conditions (`>=`, `<`, etc.) and effects (`add`, `subtract`). Boolean facts cost a bit each, and planning takes 1.6–2.3 times what it does on `BooleanWorldState`.
- **A\* planner** that looks for the cheapest plan, with a closed set, re-opening on a better path and a configurable expansion cap. (The one caveat to "cheapest" is in [Performance notes](#performance-notes).)
- **Hierarchical planning.** Composite actions (`GOAPSubPlanner`) that are an action and a planner at once — a single step at the top level, a sub-plan of `GOAPTask` children beneath, with the sub-goal defaulting to the composite's own `effects`. Expand lazily with `refine` as execution reaches each composite, or the whole tree up front with `planHierarchically` — optionally through a `GOAPSubPlanCache`, so that agents meeting the same sub-problem do not search it twice.
- **No search for a goal the facts rule out.** Before searching over a list of actions, `plan` works out what each fact could ever come to hold through them, and returns `nil` at once for a goal that cannot hold even of that: nanoseconds, where the search would have visited every state the actions reach.
- **A time to keep, and a way to stop.** A planner can be given a time for each call (`timeBudget`), stopped with the task it runs in (`stopsWhenTaskIsCancelled`) or on a word of yours (`shouldStop`). A search that was stopped says so — `.timeLimitReached`, `.cancelled` — and reports what it had found out by then.
- **Crowds off the main thread.** `GOAPPlanScheduler` runs searches on background tasks, a few at a time and the most pressing first; a newer request for an agent takes the older one's place, and a request that was given up is told to stop and not answered. An agent can be updated without searching and sent there for the rest.
- **An agent that runs the plans.** `GOAPAgent` decides each frame which action should be running, from the world as you observe it: it follows the plan, notices when the world jumps ahead or falls back, plans again only when it has to, switches goals, routes around failed actions and resists flicker — as a plain `Sendable` value that never calls into your code.
- **Search diagnostics.** `search` returns the plan together with everything the search found out: whether a missing plan means the goal is unreachable or the node limit was hit, how much work it took, how near the goal the actions get, and which actions never became applicable.
- **`GOAPPlan` value type** carrying the action sequence, total cost, and the full trajectory of intermediate states — and able to say where to pick itself up in the world as observed (`resumeIndex`, `replayed`).
- **Type-safe facts.** `BooleanWorldState` accepts any `RawRepresentable` whose `RawValue` is `Int`, so you can use enums instead of magic indices.
- **Multi-goal support** with `.priority` (first-achievable) or `.maxUtility` (best `priority - cost`) selection strategies.
- **Dynamic action cost.** Override `cost(in: State)` to let action weight depend on the world ("travel to X" varies by distance), and declare `minimumCost` so the planner can hold the cost function to its lower bound.
- **Checked against the slow way.** Besides its unit tests the library is run through randomised ones: the cost of a plan against an exhaustive search for the cheapest, an agent in a world that misbehaves, hierarchies with and without a cache, an update split in two against one made whole. Each takes a seed and a number of cases from the environment (`SWIFTGOAP_FUZZ_SEED`, `SWIFTGOAP_FUZZ_ITERATIONS`) and says how to run a failure again.
- **Dynamic action sets.** Pass `actionsFor: (State) -> [Action]` instead of a static array — generate parameterised actions ("go to room R") at planning time.

## Installation

Add to your `Package.swift`:

```swift
.package(url: "https://github.com/ultrainfinity/SwiftGOAP.git", from: "0.3.0")
```

Then depend on the `SwiftGOAP` product:

```swift
.target(name: "MyGame", dependencies: ["SwiftGOAP"])
```

Requires Swift 6.0+ (Xcode 16+). The platforms the library runs on are unchanged: iOS 13, macOS 10.15, tvOS 13, watchOS 6, and Linux.

This README describes release 0.3.0.

## What's new in 0.3.0

- **A search over a list of actions is 3 to 15 times faster than in 0.2.0**, and finds what it found: the same nodes expanded, the same plans. The [changelog](CHANGELOG.md#030--2026-12-27) sets the two versions side by side; [Benchmarks](#benchmarks) has where things stand.
- **A planner can be given a time, or told to stop**: `timeBudget`, `stopsWhenTaskIsCancelled`, `shouldStop`. See [A time to keep](#a-time-to-keep), and for what an agent makes of a search that was stopped, the article [Running an Agent](Sources/SwiftGOAP/SwiftGOAP.docc/RunningAnAgent.md).
- **`plan` does not search for a goal the facts rule out.** See [When there is no plan](#when-there-is-no-plan).
- **`GOAPPlanScheduler` plans for a crowd away from the thread that runs the game**, and `GOAPAgent.update(observing:elapsed:searching:)` lets an update leave its searches to it. See [Scaling to crowds](#scaling-to-crowds) and the article [Scaling to Crowds](Sources/SwiftGOAP/SwiftGOAP.docc/ScalingToCrowds.md).
- **Searches on several threads can share one list of actions**, at a cost of about 7% each, and `WorldState.unshared()` keeps them apart where they start from copies of one state.

Coming from 0.2, most code compiles as it is; [Migrating from 0.2 to 0.3](Sources/SwiftGOAP/SwiftGOAP.docc/MigratingTo0.3.md) has the three things that may not, and what changed without a signature. Coming from 0.1.0, the minimum toolchain is Swift 6.0 and `RichWorldState` takes a fact type of your own in place of string keys: the [changelog](CHANGELOG.md) has that migration table.

## Quick start: combat AI with `BooleanWorldState`

A simple agent that picks up a gun, loads it, and shoots an enemy. Facts are an enum, so you never deal with raw bit indices.

```swift
import SwiftGOAP

enum Fact: Int { case hasGun, gunLoaded, enemyDead }

let pickupGun = BasicAction<BooleanWorldState>(
    name: "pickupGun",
    preconditions: BooleanWorldState.facts([(Fact.hasGun, false)]),
    effects:       BooleanWorldState.facts([(Fact.hasGun, true)])
)

let loadGun = BasicAction<BooleanWorldState>(
    name: "loadGun",
    preconditions: BooleanWorldState.facts([(Fact.hasGun, true), (Fact.gunLoaded, false)]),
    effects:       BooleanWorldState.facts([(Fact.gunLoaded, true)])
)

let shootEnemy = BasicAction<BooleanWorldState>(
    name: "shootEnemy",
    preconditions: BooleanWorldState.facts([(Fact.hasGun, true), (Fact.gunLoaded, true)]),
    effects:       BooleanWorldState.facts([(Fact.gunLoaded, false), (Fact.enemyDead, true)])
)

let start = BooleanWorldState.facts([
    (Fact.hasGun, false), (Fact.gunLoaded, false), (Fact.enemyDead, false)
])
let goal = BooleanWorldState.facts([(Fact.enemyDead, true)])

let planner = GOAPPlanner<BooleanWorldState>()
let plan = planner.plan(from: start, goal: goal, actions: [pickupGun, loadGun, shootEnemy])

// plan?.actions.map(\.name) == ["pickupGun", "loadGun", "shootEnemy"]
// plan?.totalCost == 3
// plan?.states.count == 4   // start + 3 intermediate states
```

Add a `repairGun` action and the planner uses it whenever it's the cheapest path. Remove `pickupGun` and the planner returns `nil` instead of a stale FSM transition.

## Numeric goals with `RichWorldState`

When the world has quantities or names, declare its facts as an enum and say what kind each one is:

```swift
enum Hero: Int, RichFact {
    case health, potions, poisoned, location

    var kind: FactKind {
        switch self {
        case .health, .potions: return .number
        case .poisoned:         return .bool
        case .location:         return .text
        }
    }

    static let schema = RichSchema<Hero>()
}
```

The `switch` is exhaustive, so a fact added later without a kind does not compile. The last line has to be a `static let`: it is where the layout of the state is worked out, once.

Heal until full, using a finite supply of potions:

```swift
let drinkPotion = BasicAction<RichWorldState<Hero>>(
    name: "drinkPotion",
    cost: 1,
    preconditions: [.potions: .greaterThan(0), .poisoned: false],
    effects:       [.health: .add(30), .potions: .subtract(1)]
)

let start: RichWorldState<Hero> = [.health: 20, .potions: 5, .poisoned: false, .location: "camp"]

let planner = GOAPPlanner<RichWorldState<Hero>>()
let plan = planner.plan(from: start, goal: [.health: .atLeast(100)], actions: [drinkPotion])

// plan?.count == 3              // (20 → 50 → 80 → 110)
// plan?.totalCost == 3
// plan?.states.last?[.health] == .integer(110)
// plan?.states.last?.number(.potions) == 2
```

A bare value in a condition means "equals it", and in an effect "set to it", so `.poisoned: false` is a condition in one place and an effect in another. Conditions support `equals`, `notEquals`, `greaterThan`, `greaterThanOrEqual` (also spelled `atLeast`), `lessThan`, `lessThanOrEqual` (`atMost`); `equals` and `notEquals` compare numbers by value, so an integer `6` matches a real `6.0`. Effects support `set`, `add`, `subtract`.

Read a fact with `state[.health]`, which gives a `StateValue?`, or with `bool(_:)`, `number(_:)`, `integer(_:)` and `text(_:)`. A fact that was never given a value is unknown, and an unknown fact satisfies no condition — not even `.notEquals`.

> **Note**: a condition or an effect that does not fit its fact's kind — a threshold on a boolean fact, `.add` on a text fact, a string set into a number — stops the program where the action is created, not later in the middle of a search. `.add` and `.subtract` on a numeric fact that is still unknown stop it when they are applied: use `.set` first to initialise a counter. A numeric fact stays an integer while the amount added is whole and the result fits in an `Int`; otherwise it becomes a real.

## Multiple goals

Give the agent a list of goals; the planner returns the highest-priority one it can reach, together with the matching plan.

```swift
enum Survival: Int { case fed, armed, enemyDead }

let killEnemy = GOAPGoal<BooleanWorldState>(
    name: "killEnemy",
    conditions: BooleanWorldState.facts([(Survival.enemyDead, true)]),
    priority: 10
)
let eatFood = GOAPGoal<BooleanWorldState>(
    name: "eatFood",
    conditions: BooleanWorldState.facts([(Survival.fed, true)]),
    priority: 1
)

if let result = planner.plan(from: start, goals: [killEnemy, eatFood], actions: actions) {
    print("pursuing \(result.goal.name): \(result.plan.actions.map(\.name))")
}
```

Default behaviour: try goals in descending priority order and return the first that has a plan. Pass `selectingBy: .maxUtility` to instead pick the goal that maximises `priority - plan.totalCost` — useful when an expensive high-priority goal should defer to a cheap low-priority one. Among equal scores the goal listed first wins. Any `Int` is a valid priority, `Int.min` for a goal of last resort included:

```swift
let result = planner.plan(
    from: start,
    goals: [killEnemy, eatFood],
    actions: actions,
    selectingBy: .maxUtility
)
```

## Custom action types

`BasicAction` is a convenience. Anything that conforms to `GOAPAction` works — you can attach domain-specific behaviour (animation hooks, audio cues, callbacks) directly to your action type. Conform to `Sendable` if you plan to cross actor boundaries.

```swift
struct CombatAction: GOAPAction {
    typealias State = BooleanWorldState

    let name: String
    let cost: Int
    let preconditions: BooleanWorldState
    let effects: BooleanWorldState
    let animation: String
    let perform: @Sendable () -> Void
}
```

The planner returns `GOAPPlan<CombatAction>`, so you keep all that data through to execution.

## Dynamic cost

Override `cost(in:)` when what an action costs depends on the world, and declare `minimumCost` — the least it can ever cost:

```swift
enum Door: Int { case hasKey, doorOpen }

struct OpenDoor: GOAPAction {
    typealias State = BooleanWorldState

    let name = "openDoor"
    let cost = 1
    let minimumCost = 1
    let preconditions = BooleanWorldState.facts([(Door.doorOpen, false)])
    let effects = BooleanWorldState.facts([(Door.doorOpen, true)])

    // Picking the lock takes longer than turning a key.
    func cost(in state: BooleanWorldState) -> Int {
        state.get(Door.hasKey) == true ? 1 : 4
    }
}
```

The planner holds the action to its bound. In a debug build, a step that costs less than its `minimumCost` stops the search with a precondition failure that names the action — a cost function that dips below what it promised is almost always a bug. In a release build the search carries on with the cost the step reported, so a shipped game does not go down over a cost function. A negative cost stops the search in every build. The bound defaults to 0, which promises nothing; `BasicAction` reports its fixed `cost`.

The bound also saves work. Under `.maxUtility`, goals are planned from the highest priority down, and one whose priority, less the smallest `minimumCost` among the actions, cannot beat the best score so far is skipped without a search. The goal chosen is the same as if every goal had been planned, whatever order the goals are listed in. That holds as long as the bounds are true: in a release build with a cost below its bound, a goal skipped this way might have been the better one.

## Executing a plan

The planner returns the action sequence; running it is up to you. A plan's effects are predictions, so don't count actions off as you perform them — ask the plan where it stands in the world as it actually is:

```swift
// Each frame, with the state as observed right now:
switch plan.resumeIndex(from: world.state, goal: goal) {
case nil:
    replan()                        // nothing left of the plan fits the world
case plan.count:
    finished()                      // the goal holds
case let index?:
    perform(plan.actions[index])    // the first action that is still needed
}
```

`resumeIndex(from:goal:)` returns the latest point from which the rest of the plan, carried out from the observed state, still reaches the goal. It moves forward as actions complete, jumps ahead when the world gets there without the agent (someone hands over a loaded gun), and falls back when progress is undone. It returns `nil` when the world has drifted too far (a door closed, the ammo is gone) — the moment to plan again. No search runs. The check replays remainders of the plan with `satisfies` and `applying`: a number of calls that grows with the plan's length when each step needs what the one before it delivers, and with its square when later steps could already run in the observed state, as in a plan that repeats one action. That is microseconds for the plans GOAP usually produces; for one of hundreds of steps, call it when the observed state has changed rather than on every frame. The observed state has to hold every fact the remaining effects touch — an `.add` to a fact that is missing is a programmer error for `RichWorldState`, here as in planning.

`plan.replayed(from:startingAt:)` re-simulates what is left from the observed state, which gives its real trajectory and, through `totalCost`, its real remaining cost. `plan.states` holds the trajectory predicted when the plan was made: the start state, every intermediate state, and the goal-satisfying final state. Handy for visualisation and debugging.

## Running an agent

`GOAPAgent` does that bookkeeping for you, and the rest of an agent's life with it: several goals, re-planning, failed actions. It is a value that never calls into your code — hand it the world as you observe it, and it tells you what to stop, what to begin and what to carry on with.

```swift
var agent = GOAPAgent(goals: [stayFed, patrol], actions: actions)

// Each frame:
let update = agent.update(observing: world.state)
if let ended = update.ended     { stop(ended.action, ended.reason) }
if let started = update.started { begin(started) }
if let current = update.current { perform(current) }

// When an action cannot be carried out and the world looks no different for it:
agent.reportFailure(of: action)
```

- **The world is yours.** The agent keeps no model of the world; it never applies an effect to anything. An action ends when the observed world no longer needs it, so the agent moves on as work shows up, skips ahead when the world gets there by itself, falls back when progress is undone, and replaces its plan only when nothing left of it fits. A new plan that begins with the action already running does not restart it, so a goal can change without any action event; `update.goalChanged` says when it does.
- **Goals are conditions to keep true.** A goal that holds is never pursued. The agent works on the best unsatisfied goal it can plan for, and looks again when the world changes: under `.priority` a strictly more important goal takes over; under `.maxUtility` one that beats the running goal's priority less its *remaining* cost. Call `setGoals` every frame if priorities depend on the world: plans already found are scored again, and no search runs because a priority moved.
- **Failure is yours to report.** A failed action is left out of the plans for a while (doubling with each failure in a row, up to a ceiling you set), so the agent routes around it instead of planning straight back into it.
- **The same question is not asked twice.** An unchanged world costs one state comparison per update, whether the agent is running, idle or stuck. The answer of the last search for a goal stands while the world, the actions, the planner and the bans are what they were. When only the world moved, a goal is searched again no more often than `retryInterval`, and a plan that still fits keeps standing for its goal that long; a goal that takes over is always planned for afresh first. `agent.diagnostics` keeps the `GOAPSearchReport` of every search that found no plan, and `update.search` says why a search ran.
- **Time is yours too.** There is no clock: `update(observing:elapsed:)` adds what you pass to the agent's time. `inertia` keeps an action for a minimum time whatever the world says, so flickering facts do not make the agent twitch.

Because the agent only returns values, it lives wherever you put it — a `@MainActor` view model, a SpriteKit scene, an actor. Actions and goals are identified by `name`, so give each a distinct one. The DocC article "Running an Agent" covers all of this in detail.

## When there is no plan

`plan` returns `nil` whether the goal is out of reach or the search simply ran out of nodes. `search` takes the same arguments and returns a `GOAPSearchReport`, which tells the two apart and shows what the search saw on the way:

```swift
let report = planner.search(from: start, goal: goal, actions: actions)

switch report.result {
case .success(let plan):
    run(plan)
case .failure(.nodeLimitReached):
    // Cut short at `maxNodes`: a plan may still exist, so a higher limit can help.
    print(report.statistics)    // e.g. "10000 expanded, 31846 generated, 9120 states reached, …"
case .failure(.unreachable):
    // Every reachable state was tried. `closest` is as far as the actions get…
    print(report.closest.actions.map(\.name), report.remainingDistance)
    // …and these never became applicable — the usual sign of a precondition nothing establishes.
    print(report.inapplicableActions)
case .failure(.timeLimitReached), .failure(.cancelled):
    // Stopped before it could tell: see "A time to keep" below.
    print(report.statistics)
}
```

`closest` is a plan to the reached state nearest the goal, and `remainingDistance` is how much of the goal is still unmet there — for the built-in states, the number of unsatisfied facts. `inapplicableActions` lists, by name, the actions that were offered and never applied in any expanded state. `statistics` counts expanded and generated states, distinct states reached, reopened states and the peak frontier. `print(report)` puts all of it on one line for a log.

`search` finds the same plan as `plan`, and with the actions given as an array it takes about as long. With `actionsFor:` it has to tell the actions apart by name, in every state it expands; there `plan` is the call for the hot path, and `search` the one for building a domain or explaining a `nil`.

One kind of `nil` costs `plan` next to nothing. Before it searches over a list of actions, it works out what each fact could ever come to hold through them — every effect adding a possibility, none taking one away — and a goal that cannot hold even of that has no plan: a fact no action sets, a number no action moves the right way. `plan` returns `nil` for it without searching, choosing among goals passes over it, and a `GOAPAgent` does not spend an update on it. `search` still makes the search, because what the search saw is what you ask it for. `GOAPPlanner(checksReachability: false)` switches the check off.

### A time to keep

`maxNodes` limits the work of a search, and how long that work takes depends on the states, the actions and the machine. A planner can be given the time itself, and told to stop from outside:

```swift
var planner = GOAPPlanner<BooleanWorldState>()
planner.timeBudget = .milliseconds(2)            // for one call, by ContinuousClock
planner.stopsWhenTaskIsCancelled = true          // with the task the call runs in
planner.shouldStop = { frame.isOver }            // or on any word of your own
```

A search that is stopped has no plan to give: `plan` returns `nil`, `search` reports `.timeLimitReached` or `.cancelled` together with what it had found out by then — the statistics, the closest state, the actions that never applied — and `planHierarchically` fails with the same two cases, naming the search that was running. A call that chooses among goals returns what it had settled on before the stop, if anything: a plan found for an earlier goal, or a goal that holds already. Nothing worked out after the stop goes into a `GOAPSubPlanCache`, so a hike that was cut off is not remembered as one that cannot be made.

The time is for the call, whatever it does: every goal it chooses among and every level of a hierarchy share one allowance, and so do all the searches of one `GOAPAgent.update`. The planner looks at the clock, the task and your closure once for every 64 states it expands, which keeps the question out of the search's way: a search that is not stopped takes as long with a budget as without, and can overrun its time by what 64 states take. `timeBudget` needs iOS 16, macOS 13, tvOS 16 or watchOS 9; before those, `setTimeBudget(_:clock:)` takes a clock of your own.

An agent treats a search that had an update's whole time and ran out of it as it treats one that ran out of nodes: the goal has no plan for now, and is asked about again when the world moves. A search that was cancelled, or that the update got to only when its time was spent or nearly, is no answer at all, and its goal is taken up at the next update. So that one goal too hard for the time does not take every update's time from the goals after it, a goal whose search was stopped stands aside for an update whenever others are still waiting for their turn. Nothing here bans an action.

## Scaling to crowds

A crowd of agents costs little while nobody plans, and a search takes the time it takes. Where the searches are more than a frame can afford, `GOAPPlanScheduler` takes them off the thread that runs the game:

```swift
let scheduler = GOAPPlanScheduler<Int, GOAPAgentTurn<Move>>(maxConcurrentSearches: 3)

// Each frame, for every agent that is at home: everything but the searching.
let update = npc.agent.update(observing: npc.state, searching: false)
act(on: update, for: npc)
if npc.agent.hasUnansweredSearches {
    scheduler.submitUpdate(for: npc.id, priority: npc.isOnScreen ? .high : .background,
                           of: npc.agent, observing: npc.state)
    npc.isAway = true                              // leave it alone until it is back
}

// Once a frame, from a task: the agents whose searches are done.
for answer in await scheduler.drainCompleted() {
    npcs[answer.id].agent = answer.output.agent
    npcs[answer.id].isAway = false
    act(on: answer.output.update, for: npcs[answer.id])
}
```

`submit` returns at once and can be called from a frame's update. Requests wait by priority; one for an agent that already has a request takes its place, and the older one is told to stop and not answered. The update on the worker is the rest of the one at home: together they leave the agent where a single update that searched would have — the same goal, the same plan, the same step — a frame or two later, and nothing is begun on a guess meanwhile. A plain search can be sent the same way (`submitSearch`), and so can any work of your own, with a `GOAPSubPlanCache` kept by each worker if it wants one. On an Apple M4 with three workers, a frame for 2000 agents whose plans take 800 states to find costs the game's thread 0.9 ms, against 2.7 ms with every agent searching for itself. The article [Scaling to Crowds](Sources/SwiftGOAP/SwiftGOAP.docc/ScalingToCrowds.md) has the rest: what to try first, how many workers, and what a request costs.

## Hierarchical planning

A flat action set forces every step onto one level: "engage the enemy" is either a single opaque action or a dozen primitives all competing for the planner's attention. A composite action is both at once — an ordinary action to the level that contains it, sequenced by its `preconditions`, `effects`, and `cost`, and a planner of its own when execution reaches it. `GOAPSubPlanner` is the ready-made value type: its `children` are `GOAPTask`s, each either a primitive action or another sub-planner, so hierarchies nest to any depth. A composite of your own conforms to `GOAPCompositeAction`; wrap it in `GOAPSubPlanner(_:)` to use it in a task set.

A sub-plan needs a goal, and the default falls out of the action itself: the composite's `effects`, pinned to the values they actually produce — `conditions(pinning:)` turns the declaration "the enemy ends up dead" into a target the children must deliver, whatever route they take. A relative effect becomes a bound rather than an exact value: "add 30 to health" asks for at least 30 more, so children that overshoot still satisfy it. The declared effects are a promise, not a recipe. Pass `subGoal:` to compute a different goal from the starting state — required for a custom `WorldState` that doesn't adopt `PinnableWorldState`.

```swift
typealias Prim = BasicAction<BooleanWorldState>

enum Fact: Int { case hasGun, gunLoaded, enemyDead, atCover, reported }

let pickupGun = Prim(
    name: "pickupGun",
    preconditions: BooleanWorldState.facts([(Fact.hasGun, false)]),
    effects:       BooleanWorldState.facts([(Fact.hasGun, true)])
)
let loadGun = Prim(
    name: "loadGun",
    preconditions: BooleanWorldState.facts([(Fact.hasGun, true), (Fact.gunLoaded, false)]),
    effects:       BooleanWorldState.facts([(Fact.gunLoaded, true)])
)
let shootEnemy = Prim(
    name: "shootEnemy",
    preconditions: BooleanWorldState.facts([(Fact.hasGun, true), (Fact.gunLoaded, true)]),
    effects:       BooleanWorldState.facts([(Fact.gunLoaded, false), (Fact.enemyDead, true)])
)
let takeCover = Prim(
    name: "takeCover",
    preconditions: BooleanWorldState.facts([(Fact.atCover, false)]),
    effects:       BooleanWorldState.facts([(Fact.atCover, true)])
)
let radioIn = Prim(
    name: "radioIn",
    preconditions: BooleanWorldState.facts([(Fact.enemyDead, true)]),
    effects:       BooleanWorldState.facts([(Fact.reported, true)])
)

// One action at this level; a planner of its own beneath.
let engage = GOAPSubPlanner<Prim>(
    name: "engage",
    preconditions: BooleanWorldState.facts([(Fact.atCover, true)]),
    effects:       BooleanWorldState.facts([(Fact.enemyDead, true)]),
    children: [.primitive(pickupGun), .primitive(loadGun), .primitive(shootEnemy)]
)

let start = BooleanWorldState.facts([
    (Fact.hasGun, false), (Fact.gunLoaded, false), (Fact.enemyDead, false),
    (Fact.atCover, false), (Fact.reported, false),
])
let goal = BooleanWorldState.facts([(Fact.reported, true)])

let tasks: [GOAPTask<Prim>] = [
    .primitive(takeCover), .subPlanner(engage), .primitive(radioIn),
]

let result = GOAPPlanner<BooleanWorldState>().planHierarchically(
    from: start,
    goal: goal,
    tasks: tasks
)

let hierarchy = try result.get()
// hierarchy.steps.count == 3   // takeCover, engage (with its own sub-plan), radioIn

let plan = hierarchy.flattened
// plan.actions.map(\.name) == ["takeCover", "pickupGun", "loadGun", "shootEnemy", "radioIn"]
```

`flattened` collapses the hierarchy into the executable `GOAPPlan` of primitives; the unflattened `steps` keep every sub-plan alongside the sub-planner that produced it, and `states` holds the trajectory of states each level actually moves through.

Expanding the whole tree up front is one style; the other is lazy. Because `GOAPTask` conforms to `GOAPAction`, a plain `plan(from:goal:actions:)` accepts a mixed task set and treats each sub-planner as a single step — call `refine(_:from:)` when execution reaches it, and the sub-plan starts from the world as it actually is. The steps `refine` returns can themselves be sub-planners, so refine those in turn when execution reaches them. `refine` returns `nil` when the composite's preconditions don't hold or its children cannot reach the sub-goal. `planHierarchically` reports failure as a `GOAPHierarchyError`: `.noPlan` when the top level has no route to the goal, `.refinementFailed(subPlanner:depth:)` when a sub-plan falls short, `.inconsistent(after:depth:)` when the state an expansion actually reached breaks the next step or the level's goal, `.depthExceeded(subPlanner:depth:)` when expansion would nest past `maxDepth`, `.nodeLimitReached(subPlanner:depth:)` when a search stopped at `maxNodes` before it could tell, and `.timeLimitReached(subPlanner:depth:)` or `.cancelled(subPlanner:depth:)` when the planner was stopped.

Each level is planned from what its sub-planners declare, so a plan can stop working once they are expanded. Pass `recovery: .replan(maxAttempts:)` and the rest of that level is planned again from the state actually reached, routing around a sub-planner that could not be expanded. The containing level picks its route by a sub-planner's cost: give it a `dynamicCost:` closure, or call `withExpandedCost(using:)` to charge what its sub-plan really costs. `childrenFor:` and `planHierarchically(from:goal:tasksFor:)` generate tasks per state, and `planHierarchically(from:goals:tasks:selectingBy:)` chooses between several goals.

Agents that plan again and again keep expanding the same sub-planners. A `GOAPSubPlanCache` remembers those expansions:

```swift
var cache = GOAPSubPlanCache<Prim>(relevantMasks: [
    "engage": GOAPSubPlanCache.relevantMask(of: engage, sampleStates: [start]),
])

let cached = GOAPPlanner<BooleanWorldState>().planHierarchically(
    from: start, goal: goal, tasks: tasks, cache: &cache
)
// cache.statistics.hits, .misses, .hitRate
```

The plan is the one you would get without the cache. A sub-planner is looked up by its name and by the part of the state its sub-hierarchy reads or writes, so agents that differ only in facts it ignores share an entry; cached steps are checked against the actual state before they are used, and `statistics.rejections` tells you if the mask is too narrow. Over a `RichWorldState` the cache is made with `init(capacity:relevantFacts:)`, a set of your facts for each sub-planner, which `relevantFacts(of:sampleStates:extra:)` works out the same way. The cache is a value: keep one per thread, actor or group of agents, and call `invalidate()` when a sub-planner's children, costs or goal change. It pays where sub-plans take real searching and the same few situations keep coming back; keyed by the whole state, or with every agent in a state of its own, it only adds work.

## Performance notes

- `BooleanWorldState` operations are single 64-bit ALU ops. Plans of 5–10 actions over a dozen action types resolve in under a microsecond.
- The A\* loop uses a closed set with reopen-on-better-g, so stale frontier entries are discarded immediately instead of re-expanded.
- A search numbers the states it reaches and keeps one table of its own from state to number: a state generated is hashed once and looked up once, and what the search knows about it sits under its number. The hash is `WorldState.searchHash`, which defaults to `hashValue`; the two built-in states give a cheaper one — a multiplication where `Hasher` runs SipHash — and a state type of your own can do the same. Before this, hashing and the standard library's tables were three quarters of a search and more.
- The `GOAPPlanner.maxNodes` cap (default 10,000) protects against runaway searches if your action set has bad cycles or your heuristic is too weak. `search` reports `.nodeLimitReached` when the cap, rather than the goal, is what stopped it.
- The default heuristic counts unsatisfied facts. It is fast and produces sensible plans, but is not strictly admissible when one action satisfies multiple facts at once. In rare cases the returned plan may be one action longer than truly optimal — the standard GOAP trade-off.
- The planner and the agent are generic over your state and action types. Their hot paths — the search, plan following, the agent's update, the sub-plan cache and every operation of `BooleanWorldState` — are `@inlinable`, so an ordinary release build of your code compiles them for your own types; nothing has to be switched on. On the [benchmark suite](#benchmarks) cross-module optimization changes nothing beyond a tenth either way in a few benchmarks, which is what rebuilding a binary does anyway.
- `search` costs what the search behind `plan` does when the actions are an array. With `actionsFor:` it keeps track of every action by name, which on a set of random problems is several times the cost of the search itself; use `plan` there where the report is not needed.
- A planner with a `timeBudget`, a `shouldStop` or `stopsWhenTaskIsCancelled` asks once for every 64 states it expands and counts the states for it; neither can be measured against a search that is never stopped. A search that ends within 64 states reads the clock once, when it starts.
- `plan` does not search for a goal the facts rule out. Going through the actions once beforehand costs about what expanding one state does — 2–6% of a plan of a few steps on `BooleanWorldState`, 6–10% on `RichWorldState`, as measured when the check was added (#39) — and saves every state the actions can reach when the goal is one no order of them brings about. It needs the actions as a list: with `actionsFor:` they are known only state by state.
- A `GOAPAgent` update in an unchanged world makes no search and costs about 73 ns; when a fact the agent has no use for changes, about half a microsecond. The agent searches only when something a search depends on has moved. For hierarchies planned over and over, a `GOAPSubPlanCache` keyed by the facts each sub-planner reads replaces most sub-plan searches with a lookup; keyed by the whole state it only adds work.

## Benchmarks

The repository carries a benchmark suite as a package of its own:

```bash
swift run -c release --package-path Benchmarks
```

It times single operations on a state, planning, goal selection, hierarchies and the sub-plan cache, plan following, the agent, a crowd of agents, the scheduler and searches on several threads at once — 106 benchmarks, each of which first checks that its scenario does what its name says. It can save a run and compare a later one against it (`--json`, `--compare`), which is how to find out whether a change made anything slower. It also counts what the scenarios do — nodes expanded, answers from the cache, searches an agent makes — and CI compares those counts with `Benchmarks/counters.txt` on every pull request, since unlike a timing they are the same on every machine. [Benchmarks/README.md](Benchmarks/README.md) explains how the numbers are made, how far they can be trusted and where they cannot.

A selection from one run of the suite, made for release 0.3.0 on an Apple M4 (10 cores, macOS 26.7; ordinary release build, Swift 6.4; medians of 30 samples of 10 ms). A second run gave the same figures to within 5%; the agent's update in an unchanged world came out at 70 ns:

| | `BooleanWorldState` | `RichWorldState` | |
|---|---:|---:|---:|
| `satisfies`, 2 conditions | 2.7 ns | 4.8 ns | 1.8× |
| `applying`, 2 effects | 1.7 ns | 5.6 ns | 3.3× |
| `heuristicDistance`, 4 conditions | 1.7 ns | 3.4 ns | 2.0× |
| `searchHash`, what a search hashes a state with | 2.0 ns | 3.4 ns | 1.7× |
| `hashValue`, what a dictionary would | 16 ns | 16 ns | 1.0× |
| plan, 3 steps of 5 actions | 0.27 µs | 0.45 µs | 1.7× |
| plan, chain of 10 steps | 0.37 µs | 0.77 µs | 2.1× |
| plan, chain of 20 steps | 0.67 µs | 1.5 µs | 2.2× |
| plan, 1 step of 30 actions, state of 16 facts | 0.43 µs | 0.77 µs | 1.8× |
| the same, state of 64 facts | 0.44 µs | 0.76 µs | 1.7× |
| the same, state of 200 facts | — | 0.89 µs | |
| plan, 8 steps of 72 actions, state of 40 facts | 59 µs | 124 µs | 2.1× |
| no plan for a goal nothing delivers: ruled out beforehand | 7 ns | 34 ns | 5× |
| the same with the check off: all 1024 states searched | 41 µs | 74 µs | 1.8× |
| 20 random problems, 17 of them ruled out beforehand | 49 µs | 114 µs | 2.3× |

The single operations are timed through the `WorldState` protocol, as generic code that has not been compiled for the state reaches them. The planner is compiled for your state, and there the `BooleanWorldState` operations cost 0.5–0.7 ns. The `RichWorldState` columns are boolean facts, so that the two can be set side by side; numbers follow.

| | |
|---|---:|
| `RichWorldState`: a trader's errand, 8 steps over 30 flags and 6 numbers | 34 µs |
| `RichWorldState`: crafting three tools, every step arithmetic | 12 µs |
| choosing among 8 goals by utility, 8 searches | 3.1 µs |
| 20 random problems with every search made, and with `search` | 0.90 ms, 0.95 ms |
| hierarchical plan, two nested sub-planners | 3.7 µs |
| the same with recovery, through a cache keyed by relevant facts | 2.6 µs |
| that on a `RichWorldState` of flags: without a cache, and with one | 4.8 µs, 3.0 µs |
| agent update, world unchanged | 73 ns |
| agent update, a fact the agent has no use for changed | 0.53 µs |
| agent errand, 10 actions from first update to goal | 6.2 µs |
| one frame for 2000 patrolling agents, every one updated | 0.75 ms |
| a scheduled request, from asking to the answer | 7 µs |
| one frame for 2000 agents whose searches take 800 states: searched at home, and sent to a scheduler | 2.7 ms, 0.9 ms |
| a search of 1024 states alone, and on each of four threads at once over one list of actions | 40 µs, 43 µs |
| a plan over numbers alone, on each of four threads from copies of one state, and from the state unshared | 35 µs, 76 µs, 39 µs |

What the numbers say:

1. **An operation on a state is a few nanoseconds on either representation.**
2. **A plan on `RichWorldState` takes 1.6 to 2.3 times what it does on `BooleanWorldState`**, and that barely grows with the state: a boolean fact is a bit, so the same search over 200 facts takes 0.89 µs against 0.77 µs over 16. Numbers cost more than booleans, since a state that changes one takes storage of its own.
3. **Nothing has to be switched on to get these numbers.** The hot paths are `@inlinable`, so an ordinary release build compiles the planner and the agent for your types.
4. **A crowd is cheap.** A frame for 2000 agents on patrol — one in four finishing a step, one in four seeing something change, one in forty planning — takes under a millisecond: less than half a microsecond an agent.
5. **The sub-plan cache takes nearly four tenths off a hierarchical plan when keyed by the facts its sub-planners read**, and makes it twice as slow when keyed by the whole state for a crowd in which no state recurs.
6. **A search spends its time on your states and actions, not on its own bookkeeping.** It hashes a state once, with a hash that costs what the state's other operations do, and `search` gives its report for the price of the search.
7. **A goal nothing can bring about costs nanoseconds, not a search.** `plan` goes through the actions once, sees that the facts rule the goal out, and returns: 7 ns where searching the 1024 states the actions reach takes 41 µs. On the random problems, where 17 goals of 20 are of that kind, it is 18 times faster for it.
8. **The searching can leave the frame's thread.** Where a frame for 2000 agents spends two thirds of its 2.7 ms on searches of 800 states, sending those to a `GOAPPlanScheduler` leaves the game's thread 0.9 ms of it, and three workers have the searches done within 1.0 ms of the frame's start. A request costs 7 µs on top of its search, about what a search of 180 states on `BooleanWorldState` takes, so smaller searches are better made at home.
9. **Threads can share one list of actions.** A search holds the list it was given and takes nothing more from it, so four searches at once over one list take about 7% longer each than one alone. Before #44, which changed it during this release, each of the four took 378 µs (measured there), every state expanded having written to a count in the shared array. A closure that hands out one and the same array still does that; give the list. States can share too: a `RichWorldState` keeps numbers and text in storage its copies share, and four searches at once from copies of one state take 76 µs each where one alone takes 35 µs. `unshared()` gives a state storage of its own — 39 µs each — and `GOAPPlanScheduler` asks for it on the worker.

Pick `BooleanWorldState` when your facts are all boolean and there are at most 64 of them. Pick `RichWorldState` when you need numbers (health, ammunition, resources), names, or more facts than that; a plan then takes 1.6 to 2.3 times as long.

## Why this exists

There are GOAP implementations in C (stolk/GPGOAP), C++, C# (mountain-goap), Go, Rust, and Python — but until now, none in Swift. This package fills that gap with an idiomatic, dependency-free, Sendable-ready Swift API that works in games, simulations, and any other agent-based system.

## License

MIT. See [LICENSE](LICENSE).

## Further reading

- Jeff Orkin, *Three States and a Plan: The A.I. of F.E.A.R.* — the original GOAP paper.
- [stolk/GPGOAP](https://github.com/stolk/GPGOAP) — minimal C reference.
- [caesuric/mountain-goap](https://github.com/caesuric/mountain-goap) — comprehensive C# implementation.
