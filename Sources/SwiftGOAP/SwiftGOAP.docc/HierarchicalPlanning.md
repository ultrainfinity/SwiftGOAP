# Hierarchical Planning

Plan in layers: composite actions that are single steps at the top level and full sub-plans beneath.

## Overview

A flat action set forces every step onto one level — "engage the enemy" is either one opaque action or a dozen primitives the top-level search has to wade through. A composite action (``GOAPCompositeAction``) is both at once: to the level that contains it, an ordinary action sequenced by its `preconditions`, `effects`, and `cost`; when execution reaches it, a planner over its own `subActions(in:)`. ``GOAPSubPlanner`` is the ready-made value type. Its `children` are ``GOAPTask``s — each either a primitive action or another `GOAPSubPlanner` — and because `GOAPTask` conforms to `GOAPAction`, primitives and sub-planners sit side by side in one action set, with hierarchies nesting to any depth.

## Composite actions and sub-goals

Every sub-plan aims at `subGoal(from:)`. The default goal is the composite's `effects`, pinned to the values they actually produce in the starting state: `conditions(pinning:)` applied to `state.applying(effects)` pins an absolute effect to the value it sets and turns a relative one into a bound in the direction of the change — "add 3 to ammo" becomes "ammo is at least the value reached", so children that deliver more than was declared still satisfy it. The declared `effects` are a promise, not a recipe — the sub-plan may reach the goal by any route, and the state it ends in replaces the state the declaration predicted. Pass `subGoal:` to compute a goal of your own from the starting state.

The default goal needs a state that adopts ``PinnableWorldState``, as ``BooleanWorldState`` and ``RichWorldState`` do. A custom ``WorldState`` works in a hierarchy without it: give each `GOAPSubPlanner` an explicit `subGoal:`.

## Expanding as you go

`GOAPPlanner.refine(_:from:)` plans one composite on demand: a search over its sub-actions towards its sub-goal, from the state the agent is actually in. Because `GOAPTask` conforms to `GOAPAction`, the ordinary `plan(from:goal:actions:)` accepts a mixed task set and treats each sub-planner as a single step; refine each one when the execution loop arrives at it, so every sub-plan starts from the world as it is, not as the declaration predicted.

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

let planner = GOAPPlanner<BooleanWorldState>()
let start = BooleanWorldState.facts([
    (Fact.hasGun, false), (Fact.gunLoaded, false), (Fact.enemyDead, false),
    (Fact.atCover, false), (Fact.reported, false),
])
let goal = BooleanWorldState.facts([(Fact.reported, true)])
let tasks: [GOAPTask<Prim>] = [
    .primitive(takeCover), .subPlanner(engage), .primitive(radioIn),
]

// Carry out one task from the state the agent is in. A primitive is applied;
// a composite is refined where it stands and its steps carried out in turn,
// however deep they nest. Returns false when the world no longer fits.
func carryOut(_ task: GOAPTask<Prim>, in state: inout BooleanWorldState) -> Bool {
    switch task {
    case .primitive(let action):
        guard state.satisfies(action.preconditions) else { return false }
        state = state.applying(action.effects)    // a real agent performs the action here
        return true
    case .subPlanner(let composite):
        guard let subPlan = planner.refine(composite, from: state) else { return false }
        for step in subPlan.actions {
            guard carryOut(step, in: &state) else { return false }
        }
        return true
    }
}

guard let top = planner.plan(from: start, goal: goal, actions: tasks) else {
    return    // no plan exists right now
}

var state = start
for step in top.actions {
    guard carryOut(step, in: &state) else { break }    // re-plan from `state`
}
```

The steps `refine` returns are tasks, not primitives: one of them can be a sub-planner again, which is why `carryOut` calls itself instead of applying every step's declared effects. `refine` returns `nil` when the composite's own preconditions don't hold in the state at hand, or when its children cannot reach the sub-goal from there; treat it like any failed plan and re-plan the level above.

## Expanding the whole hierarchy

`GOAPPlanner.planHierarchically(from:goal:tasks:maxDepth:)` expands every sub-planner before returning. Each level is planned with its sub-planners as ordinary actions, then walked in the state the agent would actually be in: a sub-planner expands from that state towards `subGoal(from:)`, and the state its sub-plan reaches carries on to the next step. `maxDepth` bounds how deep an expansion may nest — the top level is 0, so `maxDepth: 0` allows no expansion at all (default 16).

```swift
// With the same task set: expand every sub-planner up front.
let result = planner.planHierarchically(from: start, goal: goal, tasks: tasks)

let hierarchy = try result.get()
// hierarchy.steps.count == 3   // takeCover, engage (with its own sub-plan), radioIn

let plan = hierarchy.flattened
// plan.actions.map(\.name) == ["takeCover", "pickupGun", "loadGun", "shootEnemy", "radioIn"]
```

The returned ``GOAPHierarchicalPlan`` mirrors the hierarchy: each `.subPlan` step carries the `GOAPSubPlanner` together with the plan it expanded into, `states` holds the trajectory of actual states at every level, and `flattened` collapses the tree into an executable ``GOAPPlan`` whose `totalCost` sums the primitives — not the declared costs of the sub-planners that were expanded. By default each level is planned exactly once; for worlds that change as the agent acts, prefer the lazy `refine`.

Failure comes back as a ``GOAPHierarchyError``:

- `.noPlan` — the top level has no route to the goal.
- `.refinementFailed(subPlanner:depth:)` — no sub-plan exists for that sub-planner from the state it was expanded in; `depth` is the level of the sub-plan, with the top level at 0.
- `.inconsistent(after:depth:)` — a sub-plan left the level in a state its remaining steps can't run from: a later step's preconditions, or the level's own goal, no longer hold. `after` names the sub-planner whose expansion first made the rest of the level unworkable, which is not always the step right before the one that failed.
- `.depthExceeded(subPlanner:depth:)` — expanding that sub-planner would nest deeper than `maxDepth`; `depth` is the level its sub-plan would have been at.
- `.nodeLimitReached(subPlanner:depth:)` — a search stopped at `maxNodes` expansions, so whether a plan exists is unknown. `subPlanner` is `nil` when it was the top-level search. The limit applies to each search separately: one per level, plus one per recovery attempt.
- `.timeLimitReached(subPlanner:depth:)` — the time the planner was given for the call ran out (``GOAPPlanner/timeBudget``), so whether a plan exists is unknown. The time is for the whole call: every level and every recovery attempt share it. `subPlanner` and `depth` say which search was running when it ran out.
- `.cancelled(subPlanner:depth:)` — the planner was told to stop (``GOAPPlanner/shouldStop``, ``GOAPPlanner/stopsWhenTaskIsCancelled``). Whether a plan exists is unknown.

## Recovering from a failed expansion

A level is planned from what its sub-planners declare, so two things can go wrong once they are expanded: a sub-planner turns out to have no sub-plan, or its sub-plan has a side effect the declaration didn't mention and a later step no longer fits. Pass `recovery: .replan(maxAttempts:)` to have the rest of that level planned again from the state actually reached. A sub-planner that could not be expanded is left out of the new search at the state where it failed, so the level routes around it.

```swift
let result = planner.planHierarchically(
    from: start,
    goal: goal,
    tasks: tasks,
    recovery: .replan(maxAttempts: 2)
)
```

`maxAttempts` is counted per level. When the attempts run out, or no other route exists, the failure that triggered the last attempt is returned. The result stays deterministic. The default is ``GOAPHierarchyRecovery/none``.

## Costs

The level that contains a sub-planner chooses its route by the sub-planner's cost, while `flattened.totalCost` reports what the primitives cost. A sub-planner declared cheaper than its sub-plan can therefore win over a genuinely cheaper alternative. Two tools keep the two numbers close:

- `dynamicCost:` computes the cost from the state the sub-planner would start in — cheap with a gun already in hand, expensive without one. Pass `minimumCost:` with it to state the least it returns; the planner checks every step against that bound, and stops for a cost below it in a debug build. A bound that cannot be true — negative, or above a `cost` that never changes — is rejected by the initializer.
- `withExpandedCost(using:)` returns a copy whose cost in a state is the cost of the primitives it expands into from there. It runs a search for every state in which the level considers the sub-planner, so use it for small sub-hierarchies or for the composites whose declared cost can't be trusted.

```swift
let honest = engage.withExpandedCost(using: planner)
let tasks: [GOAPTask<Prim>] = [.subPlanner(honest), .primitive(snipe)]
```

## Reusing sub-plans

An agent that plans every tick, or a crowd of agents of one kind, expands the same sub-planners over and over. ``GOAPSubPlanCache`` keeps those expansions. Pass it to any `planHierarchically` overload:

```swift
var cache = GOAPSubPlanCache<Prim>(relevantMasks: [
    "engage": GOAPSubPlanCache.relevantMask(of: engage, sampleStates: [start]),
])

let result = planner.planHierarchically(from: start, goal: goal, tasks: tasks, cache: &cache)
```

When the search reaches a sub-planner it first asks the cache for a sub-plan found earlier for that sub-planner from an *equivalent* state. A hit is replayed on the state the agent is really in, so the trajectory is exact and the plan is the one a search would have returned. A sub-planner that could not be expanded is remembered too. The top level is always searched.

What counts as equivalent is the cache's projection:

- By default it is the whole state. That is always right, and rarely useful: any fact that differs makes a new entry, and the bookkeeping costs more than it saves.
- For a ``BooleanWorldState``, `init(capacity:relevantMasks:)` keys each named sub-planner by the facts in its mask only. `relevantMask(of:sampleStates:extra:)` works the mask out: the preconditions and effects of the children and the facts the sub-goal names, through every nested sub-planner. It asks for children and sub-goals in the sample states you give it, so those have to cover every state in which a `childrenFor` or `subGoal:` closure answers differently; for fixed children and the default sub-goal one state is enough. Facts that a `cost(in:)`, `childrenFor` or `subGoal:` closure only *reads* do not show there; add them with `extra:`.
- For a ``RichWorldState``, `init(capacity:relevantFacts:)` takes a set of facts for each named sub-planner, and `relevantFacts(of:sampleStates:extra:)` works it out as the mask is worked out. The sample states have to know every number the sub-planners add to or subtract from, since the default sub-goal applies their effects to the sample. A numeric fact in the set is part of the key with its value, which is what is needed wherever the amount is tested — by a precondition, a cost, a closure, a sub-goal of your own. Where the sub-hierarchy only adds to a number or subtracts from it and the one condition on it is the default sub-goal of the sub-planner that does so — "earn a coin" — the fact can be taken out of the set: the amount does not change what to do, and the cached steps are replayed on the amount the agent has. Take out a number a precondition reads, such as ammunition that loading needs, and agents get each other's plans with no rejection to show for it.
- For any other state, pass a projection of your own to `init(capacity:projection:)`.

A projection that drops a fact the sub-hierarchy depends on is caught only in part. Before a cached sub-plan is used for a state other than the one it was found in, its steps are walked on that state; if a precondition fails or the sub-goal is not reached, the entry is set aside and the sub-planner is searched for again. `statistics.rejections` counts those and should stay at 0 — watch it while you settle on a projection. A cached sub-plan that still works but is not the one a search would pick, and a cached failure, go unnoticed. There is no safe way to round numeric facts into a key: two agents with 40 and 45 credits can need different plans.

Some rules for living with it:

- **It is a value.** It is passed `inout`, takes no lock and needs nothing from the platform. Keep one wherever planning happens — per thread, per actor, per group of agents planned together. Caches kept apart do not share what they learn.
- **Names are the key.** A name has to stand for one expansion — the same children, sub-goal and costs all the way down — so sub-planners sharing a cache need distinct names, those built per state by a `childrenFor` closure included.
- **It does not notice change.** Call `invalidate()` when a sub-planner's children, costs or goal logic change.
- **It is bounded.** At `capacity` entries (4096 by default) the least recently used quarter is dropped.
- **`withExpandedCost` searches outside it.** The searches behind an expanded cost are not cached; the expansion that follows is.

It pays where sub-plans take real searching and the same situations recur. It costs where every agent is in a state of its own, where the key is the whole state, or where sub-plans are one or two actions long. ``GOAPSubPlanCache/statistics`` tells which case you are in.

## Custom composites and dynamic task sets

A type of your own that conforms to ``GOAPCompositeAction`` works with `refine` as it is. To put it in a task set and have `planHierarchically` expand it, wrap it: `GOAPSubPlanner(_:)` accepts any composite whose sub-actions are primitives or tasks and keeps its name, costs, conditions, sub-actions and sub-goal.

```swift
let tasks: [GOAPTask<Prim>] = [.subPlanner(GOAPSubPlanner(MyComposite())), .primitive(radioIn)]
```

Task sets don't have to be fixed. `childrenFor:` generates a sub-planner's children per state, and `planHierarchically(from:goal:tasksFor:)` does the same for the top level — the hierarchical counterparts of the `actionsFor:` closure. Both are asked for every state the search visits and must answer the same way each time for the same state. Use them where the tasks do depend on the state. A level given its tasks as a list (`tasks:`, `children:`) searches over that list as it stands; a level given a closure has a list made, and every task copied into it, for every state it expands — even when the closure hands out the same array each time.

## Several goals

`planHierarchically(from:goals:tasks:selectingBy:)` picks a goal and returns it with its expanded plan. `.priority` takes the highest-priority goal whose hierarchy expands successfully; `.maxUtility` expands a plan for every goal and maximises `priority - flattened.totalCost`; any `Int` is a valid priority. If no goal can be planned, the failure is that of the highest-priority goal.
