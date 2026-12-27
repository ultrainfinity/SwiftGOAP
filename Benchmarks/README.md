# SwiftGOAP benchmarks

A suite that times the library where its users spend time: single operations on a state, planning, choosing between goals, hierarchies and the sub-plan cache, following a plan, the agent, a crowd of agents, the scheduler that plans for a crowd on other threads, and searches on several threads over one list of actions or from copies of one state. It is a package of its own, so the library's manifest stays free of executables and of Foundation.

```bash
swift run -c release --package-path Benchmarks
```

A full run takes about 45 seconds. `--help` lists the options; the ones used most:

```bash
swift run -c release --package-path Benchmarks SwiftGOAPBenchmarks --filter agent      # only what matches
swift run -c release --package-path Benchmarks SwiftGOAPBenchmarks --list              # names, nothing run
swift run -c release --package-path Benchmarks SwiftGOAPBenchmarks --quick             # a look, not a measurement
swift run            --package-path Benchmarks SwiftGOAPBenchmarks --smoke             # check everything, time nothing
swift run            --package-path Benchmarks SwiftGOAPBenchmarks --check-counters Benchmarks/counters.txt   # the same work as on record?
```

## Has my change made anything slower?

Record the numbers before, and compare after:

```bash
git switch main
swift run -c release --package-path Benchmarks SwiftGOAPBenchmarks --json Benchmarks/before.json

git switch my-branch
swift run -c release --package-path Benchmarks SwiftGOAPBenchmarks --compare Benchmarks/before.json
```

The comparison lists every benchmark with its change and gives each one of four verdicts.

| Verdict | Meaning |
|---|---|
| slower, faster | The change is real, as far as two runs can show. |
| unclear | The median moved, but the samples do not back it. Measure both again. |
| (none) | The median moved less than the threshold. |

`--fail-on-regression` makes the exit status 1 when anything is slower. Both runs have to be made on the same machine, in the same build configuration, with nothing else busy; the comparison says which recorded conditions differ. `--label` names a run in the saved file, and `--results after.json --compare before.json` compares two saved runs without measuring.

A benchmark is called slower or faster when three things hold:

1. Its median moved by more than the threshold (5%, `--threshold`).
2. The middle halves of the two runs' samples do not overlap: the slower run's lower quartile lies above the faster run's upper quartile. A noisy benchmark therefore has to move further than a quiet one — about twice the spread the report prints for it.
3. The fastest tenth of its samples moved the same way, by more than the threshold. Some benchmarks have two speeds and spend one run mostly at one and the next mostly at the other; that moves the median and leaves the fast end where it was. Code that got slower is slower at its fastest too.

A comparison needs at least 10 samples in each run; with fewer, nothing is called.

None of this protects against a machine that was busier during one run than the other: then everything is slower, by about the same amount, and the samples back it. The comparison says so when it can tell — when the empty loop of the `harness` group, which does not depend on the library, itself moved by more than 3%. It was seen: a background scan that held one core turned 54 of 69 benchmarks "slower" by 5–12% on unchanged code, the empty loop among them.

How well this works was measured on the machine the suite was developed on (an Apple M4), when the suite had 66 benchmarks:

- **The same code against itself.** Four runs of one build were compared with each other in both directions, twelve comparisons in all. No benchmark was called slower or faster in any of them; at most one of the 66 was unclear.
- **A slowdown put in on purpose.** Every sample of one run was multiplied by a factor and compared with another run. At 10% the comparison called 64 to 66 of the 66 benchmarks slower; at 8%, 62 to 65; at 6%, just over the threshold, 42 to 59.
- **A real difference.** Before the library's hot paths were made inlinable, a build with cross-module optimization was called faster in 47 or 48 benchmarks, depending on the run it was compared with, and slower in none.

## Does the library still do the same work?

A timing needs a quiet machine of your own, and a shared CI runner is neither. What a search *does* needs no such thing. How many nodes it expands, how often the sub-plan cache answers, how many times an agent searches: these come out the same on every machine, in a debug build and a release one, with a fixed hash seed or a random one. `Benchmarks/counters.txt` records them for 59 of the 106 benchmarks, 340 counts in all, and CI compares every pull request with it on macOS and on Linux.

```bash
swift run --package-path Benchmarks SwiftGOAPBenchmarks --check-counters Benchmarks/counters.txt   # exit status 1 if any count differs
swift run --package-path Benchmarks SwiftGOAPBenchmarks --write-counters Benchmarks/counters.txt   # when the change is meant
swift run --package-path Benchmarks SwiftGOAPBenchmarks --counters --filter outpost                # just look
```

It takes about five seconds in a debug build and half a second in a release one, and times nothing.

The check wants every count equal. One that went down fails it as one that went up does: a search that expands fewer nodes is good news, and still a change in what the library does that somebody should have meant. A change that means it — a better heuristic, another way of breaking ties — writes the file afresh and commits it with the code, and the pull request then shows the effect as changed lines of that file, exact and the same for every reader, where a timing would show a percentage that depends on whose machine it was. With `--filter` only the benchmarks selected are compared; `--write-counters` refuses a filter, since it would leave the others out of the file.

| Group | What is counted |
|---|---|
| `planning`, `generated actions` | For the one search: the plan's steps and cost (-1 where there is none), nodes expanded and generated, states reached and reopened, and the most the frontier held. |
| `problem sets` | The same, added up over the searches `plan` makes for the 20 problems, with how many had a plan, had none, and ran into the node limit — and how many goals were ruled out beforehand and not searched for. |
| `goals` | The priority of the goal chosen, and how many searches choosing took. |
| `hierarchy` | Over each of the 128 situations once: plans found and not found, their steps and their cost. For the top level alone, the counts of its searches. Making the tasks has nothing counted. |
| `sub-plan cache` | Over the first 2000 members of the crowd (6000 for the cache keyed by the whole state, so that it fills and evicts): the plans, and the cache's hits, negative hits, misses, rejections and evictions. |
| `agent` | Over a thousand updates of a new agent: how many searches it made and on how many updates it had an action. For an errand, the actions carried out and the searches. |
| `crowd` | Over 128 frames of a new crowd: searches, patrols finished, guards stuck, and updates that left a guard with an action. |
| `scheduler` | For a request: of 1000 made for 400 ids, how many were delivered, how many given up, and how many answers are to the latest request for their id. For the crowd, over 128 frames of 200 guards: the same counts as `crowd`, at home and through the scheduler — which have to be equal — and how many guards were sent. |

The `harness`, `state` and `following` groups have nothing counted: one operation on a state does the same work however it is written. Nor has `threads`, whose searches are ones `planning` already counts.

What this does not see is work that changed without its count changing: a node that costs twice as much to expand is still one node. That is what the timings are for. And a hierarchical plan carries no statistics of the searches behind it, so the `hierarchy` and `sub-plan cache` rows count the plans found and what the cache was asked, not the nodes expanded on the way.

How much it catches was tried by breaking the library on purpose, eight ways, one at a time, and counting again:

- **Seven of the eight changed counts**, in one to ten benchmarks each: the heuristic of `BooleanWorldState` weakened, that of `RichWorldState` weakened, the search made greedy (`g + 2h`), ties in the queue broken the other way, reopened states no longer counted, an agent that ignores `retryInterval`, and cached failures searched for again.
- **Two of those seven nothing else in the suite noticed**: with the agent ignoring `retryInterval` (18 searches became 1002) and with reopened states not counted, `--smoke` passed. The other five also failed a scenario's own check.
- **One changed nothing**: `.maxUtility` no longer passing over a goal whose best possible score cannot win. No scenario here has such a goal; the unit tests have (`MinimumCostTests`), and fail on it.

## Does a client need cross-module optimization?

No. The planner and the agent are generic over the caller's state and action types, and generic code is fast only once it has been compiled for the types it is used with. The library's hot paths are `@inlinable`, which lets an ordinary release build of the client do that. This suite is such a client: it is a package of its own that depends on the library, built with nothing but `-c release`.

What that was worth, on an Apple M4 — the same suite against the library before and after its hot paths were marked:

| | Before | After | |
|---|---:|---:|---:|
| Planning with `BooleanWorldState`, 20 random problems | 18 ms | 3.4 ms | 5.4× |
| Planning with the `RichWorldState` of that time, a dictionary; the same problems | 84 ms | 66 ms | 1.3× |
| Choosing among 8 goals, 8 searches | 115 µs | 24 µs | 4.8× |
| Hierarchical plan, two nested sub-planners | 27 µs | 6.4 µs | 4.2× |
| The same with costs taken from expansion | 45 µs | 11 µs | 4.1× |
| Agent update, world unchanged | 916 ns | 64 ns | 14× |
| Agent update, an unrelated fact changed | 9.3 µs | 0.52 µs | 18× |
| One frame for 2000 patrolling agents | 10.9 ms | 1.09 ms | 10× |

To see whether cross-module optimization adds anything on top:

```bash
swift run -c release -Xswiftc -cross-module-optimization --package-path Benchmarks SwiftGOAPBenchmarks --label cross-module
```

Nothing in the binary says how it was built, so label such a run. On an Apple M4 it differs from the ordinary build in three or four benchmarks of 70, all in the crowd and the agent, by 8–12% and not in a steady direction: the crowd ran 9% faster with it in one pair of builds and 10% slower in the pair before. That is what rebuilding a binary does to code this tight (see below), not something the ordinary build lacks.

A function on the hot path that is added without `@inlinable` looks different: a benchmark several times faster with cross-module optimization than without. It shows only if a benchmark reaches the function. `withExpandedCost` was missed that way, 2.5 times slower than it had to be, until a benchmark was written for it.

What it costs: a client compiles the planner and the agent for its own types, so its build does more. A clean release build of this suite takes about 40% more compiler time than against the library before the change (11 s to 15 s of processor time), and its binary is 29% larger (1.10 MB to 1.42 MB). A debug build of a client runs as it did.

## How the numbers are made

Timing code is easy to write and easy to get wrong. This is what the suite does about the usual ways.

**The work is real.** Every benchmark runs its operation in a loop of its own and returns a checksum built from every result. Nothing is called per iteration but the operation, and work whose result is summed and handed back cannot be optimised away. Inputs for the single-operation benchmarks come from tables of 1024 random values, so nothing is a compile-time constant and the branch predictor has no pattern to learn.

**The scenario does what its name says.** Before anything is timed, every benchmark checks itself: that the planner found a plan of the promised length, that both state representations expanded the same number of nodes on the same problem, that choosing a goal made the number of searches the benchmark's name states, that recovery rescued exactly the plans that fail without it, that a cached plan equals the uncached one, that the agent is in the state the benchmark is about. A benchmark of a planner that quietly returns `nil` is the fastest benchmark there is. A failed check stops the run.

**Waiting for other threads can be left out.** One row of the `scheduler` group times what a single thread spends on a frame while workers do the searching. The frame has to wait for the workers before the next can begin, or the scenario would not be the same from sample to sample; `offTheClock` in `Harness.swift` takes that wait out of the sample. No other row uses it, and the row beside it times the same frames with the wait left in.

**The same work every time.** Every scenario is generated from a fixed seed. Samples of one benchmark must return the same checksum, in every process that takes them; the report says so if they do not. And the suite restarts itself with `SWIFT_DETERMINISTIC_HASHING=1`: Swift otherwise seeds its hash tables differently in every process, which lays out every dictionary and set differently and moved the timings of a search by up to 13% from one launch to the next on the development machine. `--random-hashing` turns this off. (A search has since stopped keeping its states in those tables; the sub-plan cache, the agent and `search` over actions from a closure still use them.)

**Samples of a sensible length.** For each benchmark the iteration count is raised until one batch takes about 10 ms, so that reading the clock is lost in the noise. A benchmark whose single iteration took longer than that would run one iteration a sample; none does now, the longest being a set of problems planned on `RichWorldState`, at about 1.3 ms. One benchmark is given longer samples: the cache keyed by the whole state needs about 50 ms to hold several of the evictions its cost comes in.

**Rounds, each in a new process.** The 30 samples of a benchmark are not taken in one go. The suite is gone through five times, each benchmark giving six samples per pass after one batch thrown away as warm-up. A machine has stretches of a few hundred milliseconds in which everything runs half again as slow: another process wakes up, the thread is moved to a slower core. Taken consecutively, the samples of whichever benchmark was running are mostly inside such a stretch and their median is wrong by 30–40%; this was observed. Spread over rounds, a stretch spoils a few samples of a few benchmarks and the median steps over them.

Each round is taken by a newly started copy of the program. Where a process's memory happens to land moves some benchmarks by several percent for as long as that process lives — comparing two states of the dictionary-backed `RichWorldState` the library then had took 215 ns in some processes and 231 ns in others, steadily in each. Samples taken inside one process all agree with each other about that and disagree with the next launch, so no number of them shows it. With a process per round the difference is in the samples, where the spread reports it and a comparison allows for it. Each process first keeps the processor busy for a fifth of a second, because a process that has just started runs slower at first. `--one-process` takes every round in the same process, for a profiler or a debugger. On Apple platforms the suite also asks for the fast cores.

**Median, fastest and spread.** The median is the result: one sample that an interrupt landed on is slow by any amount and should not move it. The fastest sample is shown beside it, as the nearest any sample came to the time the work takes undisturbed. The spread says how far the middle half of the samples reaches either side of the median; a row above ±5% is marked `noisy` and cannot show a change smaller than about 10%.

**Time per node.** For the benchmarks that are one search or a fixed set of them, the report divides the time by the number of nodes the search expands. A search that got slower at each node and a search that now visits more nodes are different problems, and the time alone does not tell them apart.

**Where it was measured.** The report starts with the library's commit — and whether the working tree had changes it does not hold — the compiler, the build configuration, the processor and the system. `--json` saves all of that with every sample, which is what `--compare` reads.

## What the numbers do not say

**The one-operation figures are rates, not delays.** The `state` group times an operation in a loop that does nothing else. The iterations do not depend on each other, so a processor works on several at once, and a call of two nanoseconds here does not add two nanoseconds to code that waits for its result. The group has two flavours for `BooleanWorldState` because the answer depends on the caller: called through the `WorldState` protocol, as generic code that has not been compiled for the state calls it, an operation costs about 2 ns; where the compiler sees the concrete type, as it does in the planner once that is compiled for the client's types, it costs 0.5–0.7 ns — little more than the loop around it, which the `harness` group times alone at 0.26 ns. The ratio between the two representations follows: on single operations counted the first way `RichWorldState` takes from as long as `BooleanWorldState` (hashing) to a little over three times as long (`applying`), and on whole plans 1.2 to 1.6 times as long, which is the figure to plan by.

**A rebuilt binary is a different layout.** Changing any code moves the rest, and where a loop of a few instructions lands in memory can change its speed by several percent. Between two builds, the nanosecond-scale rows moved by up to 7% with no change to the code they time. Treat a small change in the `state` group after an unrelated edit as likely to be this. It reaches past that group: one line added to the suite's own `main.swift`, with the library and every benchmark untouched, made the three `crowd` rows 9–10% slower and `agent/update, unrelated fact changing/a goal has no plan, retry 1` 8% slower, in every sample of every round, so the comparison called them slower and had no way to know better. Those rows have two speeds a build can land on — about 0.99 ms and 1.08 ms for the frame of 2000 agents. When they move after a change that does not touch what they time, add an unrelated line and build again before believing it. The planning rows stayed within the threshold through all of this.

**One hash seed is one layout of every table.** The fixed seed makes runs of the same code agree. A change that alters the order of insertions or the size of a table gets a different layout, which can show as a difference of a few percent that another seed would not show. If a small change in a benchmark of the sub-plan cache or the agent is surprising, measure both sides a few times with `--random-hashing`. A plain search is not affected: its table of states is its own, and the two built-in states hash for it the same in every process — but for a `RichWorldState` with text in it, since a string's part in that hash comes from its `hashValue`.

**What is not measured at all.** Allocations, the slowest single call rather than the typical one, memory use, and domains of hundreds of actions. Planning on several threads is measured on up to four tasks, and through `GOAPPlanScheduler` on three workers; how it grows with more is not.

The suite does not pin the process to a core or control frequency scaling. Four runs of the same build differed by 1.6% on the typical benchmark and by 8.5% on the worst (measured when the suite had 66 benchmarks). Numbers from different machines or compilers are not comparable; ratios within one run mostly are.

## What is measured

| Group | What it answers |
|---|---|
| `harness` | What does the loop around a one-operation benchmark cost by itself? |
| `state` | `satisfies`, `applying`, `heuristicDistance`, `hashValue`, `searchHash` and `==`, for both representations, through the protocol and inlined. |
| `planning` | One `plan` call: a three-step combat plan; chains of 5, 10 and 20 steps; a one-step plan among 10, 30 and 100 actions, and among 30 in states of 64, 100 and 200 facts; a goal that cannot be reached; an eight-step plan among 72 actions over 40 facts; a trader's errand over 30 flags and 6 numbers with a cost read from the state; a numeric crafting problem. |
| `problem sets` | 20 random problems with branching searches, some solvable and some not; `plan` on both representations, `plan` with every search made, and `search` against that. Seventeen of the twenty goals are ones the facts rule out, which `plan` turns away without a search. |
| `goals` | Choosing among 8 goals by priority and by utility, where utility needs one search and where it needs eight. |
| `generated actions` | `actions:` against `actionsFor:`, and on a `RichWorldState` actions given once against actions built for every state. |
| `hierarchy` | Expanding a task set with two nested sub-planners, a quarter of whose first plans cannot be expanded: without recovery, with it, with the sub-planner's cost taken from its expansion (`withExpandedCost`), and the top level alone. And what making the set of tasks costs, for code that makes its tasks more than once. |
| `sub-plan cache` | The same hierarchy for a crowd of agents: no cache, a cache keyed by the whole state, a cache keyed by the facts the tasks read; and, on a `RichWorldState`, no cache against one keyed by those facts. |
| `following` | `resumeIndex` where each step depends on the one before and where one action repeats, at 10 and 50 steps; `replayed`. |
| `agent` | `GOAPAgent.update` when nothing changes (on both representations), when an unrelated fact changes, and with a goal that has no plan under two retry intervals; a whole errand on both representations; `setGoals` with moving priorities. |
| `crowd` | One frame for 100, 500 and 2000 agents on patrol, each shown its own world and updated: one in four finds its step done, one in four sees an unrelated fact change, two see nothing new, and one in forty plans its next round. |
| `scheduler` | `GOAPPlanScheduler` on three workers. What a request costs from asking to the answer when its work takes no time. Then one frame for 2000 guards whose patrol takes a search of 800 states: every guard searching in its update; updated without searching, sent to the scheduler and waited for; and the same with the waiting left out of the time, which is what the frame's own thread spends. |
| `threads` | The search of 1024 states with no plan, on one task and on each of two and four tasks at once, all reading one array of actions, on both representations. The ratio to the first row says what sharing the list costs. Each sample starts its tasks and waits for them, which is a few microseconds spread over at least sixteen searches. On a machine with fewer than four cores free the last row measures the shortage of cores. The facts are all yes or no, on `RichWorldState` too, so nothing but the list is shared. Then the trader's errand of `planning`, whose state has numbers, planned on one, two and four tasks from copies of one start state, and on four from the state `unshared()`: the first three say what sharing a state's storage costs, the fourth what is left when it is not shared. And the same errand asked of `GOAPPlanScheduler` on three workers, every request from a copy of the one state: the time for all the answers, divided by how many there were, as the `scheduler` group's first row is. Last, the squad's hierarchy of `hierarchy`, planned with recovery on one, two and four tasks at once over one set of tasks, without a cache and with a cache for each task that stays warm from sample to sample. A hierarchical plan is a few short searches and many small allocations, so these rows say as much about the system's allocator as about the library: `MallocNanoZone=1` in the environment changes them. |

To add one, register it in the file for its group with `registry.add(group, name, variant:unit:expansions:counters:check:)`: a closure taking the iteration count and returning a checksum, a `check` returning `nil` when the scenario does what its name says, and, for a search, `expansions` returning how many nodes one iteration expands. Where the scenario does work that can be counted, give it `counters` as well: a closure returning `[Count]`, made on a scenario of its own so that it leaves alone whatever the timed loop keeps from batch to batch. Then write `Benchmarks/counters.txt` afresh, or CI will say the new benchmark is not in the file.
