# Changelog

All notable changes to **SwiftGOAP** are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html). Until 1.0, minor versions may contain breaking changes.

## [Unreleased]

### Added

- `GOAPSubPlanCache`: an opt-in, bounded cache of sub-planner expansions. The `planHierarchically` overloads take it as `cache: &cache`; a sub-planner met again from an equivalent state is expanded from the cache, with the cached steps replayed on the actual state, and a sub-planner that could not be expanded is not searched for again. Entries are keyed by sub-planner name and a projection of the state: the identity by default, or, for a `BooleanWorldState`, the facts the sub-hierarchy reads or writes (`init(capacity:relevantMasks:)` with `relevantMask(of:sampleStates:extra:)`), so that agents differing in unrelated facts share entries. The cache is a `Sendable` value with no lock and nothing from the platform: keep one wherever the planning happens. `invalidate()` drops everything; `statistics` counts hits, misses and evictions. Without a cache nothing changes, in results or in speed. 14 tests, bringing the suite to 230.
- `GOAPPlan.resumeIndex(from:goal:)`: where to pick a plan up in the world as observed — the index of the first action still needed, `count` when the goal holds, `nil` when no remainder of the plan leads to the goal. It moves forward as actions complete, jumps ahead when the world gets there by itself and falls back when progress is undone; it handles relative effects, works with any `WorldState` and runs no search. `GOAPPlan.replayed(from:startingAt:)` re-simulates the rest of a plan from an observed state, for its real trajectory and remaining cost. `GOAPGoal.isSatisfied(by:)`. 21 tests, bringing the suite to 185.
- `GOAPAction.minimumCost`, a lower bound on `cost(in:)`. It defaults to 0, so existing actions are unaffected; `BasicAction` reports its fixed `cost`, `GOAPSubPlanner` takes a `minimumCost:` argument next to `dynamicCost:`, and `GOAPTask` and wrapped composites pass the bound through. In a debug build the search stops with a precondition failure naming the action when a step costs less than its declared bound; in a release build it carries on with the cost the step reported. `plan(from:goals:actions:selectingBy: .maxUtility)` uses the bound to skip goals whose priority, less the smallest `minimumCost` among the actions, cannot beat the best score so far; the goal chosen is unchanged. 19 tests, bringing the suite to 164.
- `GOAPPlanner.search(from:goal:actions:)` and its `actionsFor:` / `GOAPGoal` overloads: the same search as `plan`, returning a `GOAPSearchReport`. Its `result` holds the plan or a `GOAPSearchFailure` — `.unreachable` when every reachable state was examined, `.nodeLimitReached` when the search stopped at `maxNodes` — where `plan` returns `nil` for both. The report also carries `GOAPSearchStatistics` (expanded, generated, reached and reopened states, peak frontier), `closest` (a plan to the reached state nearest the goal) with `remainingDistance`, and `inapplicableActions` (names of actions that were offered and never applied). Reports, statistics and failures have log-friendly descriptions. 27 tests, bringing the suite to 145.
- Hierarchical planning types: `GOAPCompositeAction` / `GOAPSubPlanner` / `GOAPTask`. A composite is an ordinary action to the level that contains it and a planner over its own children when execution reaches it; the sub-plan's default goal is the composite's `effects` pinned via `PinnableWorldState.conditions(pinning:)`; pass `subGoal:` to the initializer to supply a goal of your own.
- `GOAPPlanner.refine(_:from:)` for lazy expansion of one composite from the state execution actually reached (`nil` when the composite's preconditions don't hold there or its children fall short), and `planHierarchically(from:goal:tasks:maxDepth:recovery:)` for expanding the whole hierarchy up front. Returns a `Result` of `GOAPHierarchicalPlan` (per-level `steps`, actual `states`, `flattened` executable primitives) or `GOAPHierarchyError` (`.noPlan`, `.refinementFailed(subPlanner:depth:)`, `.inconsistent(after:depth:)`, `.depthExceeded(subPlanner:depth:)`, `.nodeLimitReached(subPlanner:depth:)`). `.inconsistent` names the sub-planner whose expansion first broke the level; `.nodeLimitReached` separates a search cut short by `maxNodes` from a goal that cannot be reached.
- `GOAPHierarchyRecovery`: with `.replan(maxAttempts:)`, a level whose plan does not survive expansion has its remaining steps planned again from the state actually reached, leaving out a sub-planner that could not be expanded. The default, `.none`, plans each level once.
- `GOAPSubPlanner` options: `dynamicCost:` for a state-dependent cost, `withExpandedCost(using:)` to charge what the sub-plan really costs, `childrenFor:` for children generated per state, and `init(_:)` to wrap any `GOAPCompositeAction` so `planHierarchically` can expand it.
- `planHierarchically(from:goal:tasksFor:)` for a top-level task set generated per state, and `planHierarchically(from:goals:tasks:selectingBy:)` for choosing between several goals.
- `PinnableWorldState`, a refinement of `WorldState` with one requirement, `conditions(pinning:)`, which turns effects into goal conditions. `BooleanWorldState` adopts it by bit-mask intersection. `RichWorldState` pins a `set` effect with `.equals` on the value reached and turns `add` / `subtract` into `.greaterThanOrEqual` / `.lessThanOrEqual`, so a sub-plan that delivers more than the declared change still satisfies the goal. `WorldState` itself is unchanged: existing conformers keep compiling, and can take part in a hierarchy by passing `subGoal:` explicitly.
- 61 hierarchical-planning tests (sub-goal pinning, lazy `refine`, nested sub-planners, numeric sub-goals, recovery, costs, custom composites and states, dynamic task sets, multiple goals, every `GOAPHierarchyError` case), bringing the suite to 118, plus a DocC article under Sources/SwiftGOAP/SwiftGOAP.docc.

### Changed

- `StateCondition.equals` / `.notEquals` now compare an `.integer` and a `.real` by numeric value, so `.equals(6)` matches a fact holding `6.0`. Values of the same case, and non-numeric values, compare exactly as before.
- `.maxUtility` plans goals from the highest priority down, so the goals most likely to set a high bar come first and as many of the rest as possible are skipped without a search. How much work is saved no longer depends on the order of `goals`: with the best goal listed last, eight one-step goals took eight searches and now take one. The goal chosen is unchanged, ties included — among equal scores the one listed first still wins ([#13](https://github.com/ultrainfinity/SwiftGOAP/issues/13)).
- `GOAPHierarchyError.depthExceeded` reports `depth:` next to `subPlanner:`, like the other cases that name a level: the level the refused sub-plan would have been at, one past `maxDepth`. The error type is new in this release, so no released code is affected ([#14](https://github.com/ultrainfinity/SwiftGOAP/issues/14)).
- The initializers of `GOAPSearchReport` and `GOAPSearchStatistics` are internal. Reports come from `GOAPPlanner.search`; keeping their construction to the library lets them gain fields in a later release without breaking anyone. Both types are new in this release ([#11](https://github.com/ultrainfinity/SwiftGOAP/issues/11)).
- The documentation of `GOAPPlan.resumeIndex(from:goal:)` says what a call costs: a number of `satisfies` and `applying` calls proportional to the plan's length when each step needs what the one before it delivers, and up to `count² / 2` when later steps can already run in the observed state, as in a plan that repeats one action. The README no longer calls it "a handful" ([#12](https://github.com/ultrainfinity/SwiftGOAP/issues/12)).

### Fixed

- A goal whose priority is at or near `Int.min` no longer stops the program under `.maxUtility`. `priority - plan.totalCost` left the range of `Int` as soon as the plan cost anything — in release builds too, and since 0.1.0 — and so did the test that skips goals. The score now stops at `Int.min`. `planHierarchically(from:goals:…)` had the same fault ([#13](https://github.com/ultrainfinity/SwiftGOAP/issues/13)).
- Under `.maxUtility`, a goal that scores exactly `Int.min` — priority `Int.min`, already satisfied — was never chosen, even as the only goal; `.priority` returned it. It is chosen now, by `plan(from:goals:…)` and `planHierarchically(from:goals:…)` alike ([#13](https://github.com/ultrainfinity/SwiftGOAP/issues/13)).
- An executable that uses `RichWorldState` numeric effects and does not import Foundation failed to link on Linux (`undefined reference to symbol 'round'`): adding to an `.integer` fact called into libm, which neither the package nor such a client links. The whole-number check is now plain comparisons and conversions. The Linux CI job builds and runs a client package that never imports Foundation, in debug and release, so this cannot come back unnoticed ([#9](https://github.com/ultrainfinity/SwiftGOAP/issues/9)).
- `.add` / `.subtract` on an `.integer` fact no longer traps when the delta is a whole number no `Int` can hold (`.add(1e20)`, an infinite delta) or when the sum overflows: the fact becomes `.real`, as it does for a fractional delta ([#9](https://github.com/ultrainfinity/SwiftGOAP/issues/9)).
- A step that costs less than its action's `minimumCost` no longer takes down a release build. The check stays a precondition failure where assertions are on; in a release build the search plans with the cost as reported, which keeps the plan the cheapest for the real costs — only `.maxUtility`, which skips goals on the strength of the bound, may then pass over a goal that would have won. A negative cost is still fatal everywhere ([#10](https://github.com/ultrainfinity/SwiftGOAP/issues/10)).
- `GOAPSubPlanner` rejects a `minimumCost:` that cannot be true where it is declared — a negative one, or one above `cost` when there is no `dynamicCost` — instead of accepting it and failing on the first step of a search ([#10](https://github.com/ultrainfinity/SwiftGOAP/issues/10)).
- Two documentation examples that did not compile: the README's `CombatAction` now declares `typealias State = BooleanWorldState`, which the compiler cannot infer from the property types, and the fact-enum example in `BooleanWorldState`'s doc comment spells out `Fact.enemyDead` / `Fact.hasGun`, since the generic overloads give `.enemyDead` no type to resolve against.

## [0.1.0] — 2026-05-14

First public release. The first open-source GOAP (Goal-Oriented Action Planning) library for Swift.

### Added

- `WorldState` protocol with `Conditions` / `Effects` associated types, both `Sendable`.
- `BooleanWorldState` — bitmask-backed state with up to 64 boolean facts. O(1) `satisfies` / `applying` / heuristic. Enforces the invariant `bits & ~mask == 0` on construction.
- `RichWorldState` — `[String: StateValue]` with `bool`/`integer`/`real`/`text` values. Supports numeric comparison conditions (`>=`, `<`, …) and additive effects (`set`, `add`, `subtract`). `.add` / `.subtract` trap on missing or non-numeric facts.
- `GOAPAction` protocol + `BasicAction<State>` concrete type. Optional `cost(in: State) -> Int` override for dynamic, state-modulated costs (default returns the static `cost`).
- `GOAPGoal<State>` with `name`, `conditions`, and `priority`.
- `GOAPPlan<Action>` value type carrying the action sequence, the full trajectory of intermediate states, and a computed `totalCost`.
- `GOAPPlanner<State>` running A\* with a closed-set + reopen-on-better-g optimisation and a configurable `maxNodes` cap.
- Single-goal `plan(from:goal:actions:)` plus a dynamic-action overload `plan(from:goal:actionsFor:)` that generates the action set per-state.
- Multi-goal `plan(from:goals:actions:selectingBy:)` with two strategies: `.priority` (first achievable) and `.maxUtility` (maximise `priority - totalCost`).
- `PriorityQueue<Element>` binary min-heap (conditionally `Sendable`).
- Type-safe fact overloads: any `RawRepresentable` whose `RawValue` is `Int` works with `BooleanWorldState.facts/set/get/clear`.
- `Sendable` conformance on every public type — builds clean under `-strict-concurrency=complete`.
- DocC catalog (`Sources/SwiftGOAP/SwiftGOAP.docc`) with module overview and Topics groupings.
- 54-test suite, including property-based fuzz tests (300 random problems, deterministic SplitMix64 seed) and XCTMeasure performance baselines.
- GitHub Actions CI matrix: macOS 15 + Linux (swift:6.0) with debug, release, and strict-concurrency builds.

### Notes

- Pure Swift, zero runtime dependencies. The only dev-time dependency is `apple/swift-docc-plugin` for documentation generation.
- The default planning heuristic is "count of unsatisfied facts". This is fast but not strictly admissible when one action can satisfy several conditions at once, so A\* may occasionally return a plan one step longer than optimal — the standard GOAP trade-off.

[Unreleased]: https://github.com/ultrainfinity/SwiftGOAP/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/ultrainfinity/SwiftGOAP/releases/tag/v0.1.0
