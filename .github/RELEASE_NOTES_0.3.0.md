# SwiftGOAP 0.3.0

A search over a list of actions is 3 to 15 times faster and finds what it found. A planner can be given a time, or told to stop. `plan` does not search for a goal the facts rule out. And `GOAPPlanScheduler` plans for a crowd away from the thread that runs the game.

```swift
.package(url: "https://github.com/ultrainfinity/SwiftGOAP.git", from: "0.3.0")
```

Swift 6.0 or later; iOS 13, macOS 10.15, tvOS 13, watchOS 6, Linux. No dependencies.

Timings are medians from an Apple M4, ordinary release build, Swift 6.4. Where 0.2.0 is set against 0.3.0, both versions' benchmark suites were run in turn for this release, twice, with the same result to within 5% but for the agent's update in an unchanged world (below). A figure from the pull request that made a change says so.

## Highlights

**1. A search over a list of actions is 3 to 15 times faster** ([#27](https://github.com/ultrainfinity/SwiftGOAP/issues/27)). It numbers the states it reaches and keeps one table of its own, hashes a state once with a hash that costs what the state does, and copies no action until the plan is made. It expands the same nodes in the same order and returns the same plans and statistics.

| | 0.2.0 | 0.3.0 | |
|---|---:|---:|---:|
| plan, 3 steps of 5 actions | 1.95 µs | 0.27 µs | 7.2× |
| plan, 1 step of 100 actions | 15.8 µs | 1.08 µs | 15× |
| plan, 8 steps of 72 actions over 40 facts | 701 µs | 59 µs | 12× |
| `RichWorldState`: crafting, every step arithmetic | 38.5 µs | 11.6 µs | 3.3× |
| choosing among 8 goals by utility | 23.8 µs | 3.1 µs | 7.8× |
| hierarchical plan, two nested sub-planners | 6.5 µs | 3.7 µs | 1.8× |
| agent errand, 10 actions from first update to goal | 10.2 µs | 6.2 µs | 1.6× |
| one frame for 2000 patrolling agents | 1.00 ms | 0.75 ms | 1.3× |

**2. `plan` does not search for a goal the facts rule out** ([#29](https://github.com/ultrainfinity/SwiftGOAP/issues/29)). It goes through the actions beforehand and returns `nil` for a goal that cannot hold even of everything each fact could come to be: 7 ns, where searching the 1024 states the actions reach takes 41 µs. Twenty random problems, seventeen of them of that kind, take 49 µs where they took 3.34 ms in 0.2.0, and 0.90 ms with the check off. No answer changes; `GOAPPlanner(checksReachability: false)` has `plan` search every time.

**3. A planner can be given a time, or told to stop** ([#33](https://github.com/ultrainfinity/SwiftGOAP/issues/33)): `timeBudget`, `stopsWhenTaskIsCancelled`, `shouldStop`. A search that was stopped reports `.timeLimitReached` or `.cancelled`, with what it had found out by then. A budget that is never reached costs nothing that can be measured: 40.4 µs against 40.6 µs for a search of 1024 states.

**4. `GOAPPlanScheduler`: planning for a crowd off the main thread** ([#34](https://github.com/ultrainfinity/SwiftGOAP/issues/34)). Requests run a few at a time on background tasks, the most pressing first; a newer request for an agent takes the older one's place. A frame for 2000 agents whose searches take 800 states costs 2.7 ms with every agent searching for itself; sent to three workers, it costs the frame's own thread 0.9 ms. A request costs 7 µs on top of its work.

**5. An agent's update can leave its searches for later** ([#34](https://github.com/ultrainfinity/SwiftGOAP/issues/34)): `update(observing:elapsed:searching: false)` does everything but search, and `hasUnansweredSearches` says whether anything was left. The update that finishes it, on a worker or at home, leaves the agent where a single update would have.

**6. Searches on several threads can share one list of actions** ([#43](https://github.com/ultrainfinity/SwiftGOAP/issues/43), [#45](https://github.com/ultrainfinity/SwiftGOAP/issues/45)). Four searches at once over one list of actions take 43 µs each, against 40 µs for one alone; before the change each took 378 µs (measured in #44). `WorldState.unshared()` does the same for searches that start from copies of one `RichWorldState` with numbers: 76 µs each on four threads, 39 µs unshared, 35 µs for one alone. The scheduler asks for it by itself.

**7. Tested against the slow way** ([#36](https://github.com/ultrainfinity/SwiftGOAP/issues/36)). Seventeen randomised tests take a seed and a number of cases from the environment (`SWIFTGOAP_FUZZ_SEED`, `SWIFTGOAP_FUZZ_ITERATIONS`): the cost of a plan against an exhaustive search, an agent in a world that misbehaves, hierarchies with and without a cache, an update split in two against one made whole. The benchmark suite counts what its scenarios do — 340 counts of 59 benchmarks — and CI compares them on every pull request. The library has 543 tests.

**8. Two new articles**: [Scaling to Crowds](https://github.com/ultrainfinity/SwiftGOAP/blob/v0.3.0/Sources/SwiftGOAP/SwiftGOAP.docc/ScalingToCrowds.md) and [Migrating from 0.2 to 0.3](https://github.com/ultrainfinity/SwiftGOAP/blob/v0.3.0/Sources/SwiftGOAP/SwiftGOAP.docc/MigratingTo0.3.md).

## Breaking changes

Most code written against 0.2 compiles as it is. Three things may not; [Migrating from 0.2 to 0.3](https://github.com/ultrainfinity/SwiftGOAP/blob/v0.3.0/Sources/SwiftGOAP/SwiftGOAP.docc/MigratingTo0.3.md) has each with what to do.

- `GOAPSearchFailure` and `GOAPHierarchyError` have two cases more, `.timeLimitReached` and `.cancelled`. A `switch` that names every case needs them.
- `GOAPAgent.update(observing:elapsed:)` is `update(observing:elapsed:searching:)`. Calls compile and do what they did; a protocol of your own that `GOAPAgent` conformed to through the two-parameter method is no longer met by it.
- `WorldState` has an associated type more, `Reachability`, and four requirements more: `reachability(with:)`, `mayHold(_:in:)`, `searchHash`, `unshared()`. All have defaults. A state type of your own needs no change unless it already has a nested type called `Reachability`.

## What is slower

An agent's update in a world that has not changed takes 3 to 11 ns more than in 0.2.0: 66 ns to 70–73 ns with a plan running, 38 ns to 45–48 ns when the agent is stuck. The same update over a `RichWorldState` was called slower in one of the two comparisons (112 ns to 121 ns) and not in the other (122 ns to 120 ns). Every other row of the suite is faster or as it was.

## Known and not done

- `planHierarchically` on four threads over one set of tasks takes about twice as long for each plan as on one thread (measured in #46) ([#47](https://github.com/ultrainfinity/SwiftGOAP/issues/47)).
- The planner does not unshare a state by itself. Work of your own that plans on several threads from copies of one `RichWorldState` asks for `unshared()` once, on the thread that searches.
- Timings were made on one machine. Linux and Swift 6.0 are built and tested in CI, and not timed.

## Issues

Closed in this release: [#27](https://github.com/ultrainfinity/SwiftGOAP/issues/27), [#29](https://github.com/ultrainfinity/SwiftGOAP/issues/29) (its reachability pre-pass; the precondition-aware heuristic it also proposed is not in this release), [#33](https://github.com/ultrainfinity/SwiftGOAP/issues/33), [#34](https://github.com/ultrainfinity/SwiftGOAP/issues/34), [#36](https://github.com/ultrainfinity/SwiftGOAP/issues/36), [#43](https://github.com/ultrainfinity/SwiftGOAP/issues/43), [#45](https://github.com/ultrainfinity/SwiftGOAP/issues/45).

The full list of changes is in the [changelog](https://github.com/ultrainfinity/SwiftGOAP/blob/v0.3.0/CHANGELOG.md).
