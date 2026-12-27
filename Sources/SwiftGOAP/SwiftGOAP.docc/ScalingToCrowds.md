# Scaling to Crowds

Run hundreds of agents without a search ever holding up a frame.

## Overview

A crowd of ``GOAPAgent``s costs little while nobody plans: an update that finds its world unchanged is one comparison, and a frame for 2000 agents on patrol takes under a millisecond. What a frame cannot afford is the searching. One hard search, or fifty easy ones that happen to fall in the same frame, and the frame is late.

There are three things to do about it, in the order to try them.

1. **Nothing.** Measure first. Most searches in most games take microseconds, and an agent searches only when its plan stops fitting the world.
2. **Give the frame a time budget.** ``GOAPPlanner/timeBudget`` cuts the searches of one update short, and the agent takes up what was left at the next. Everything stays on one thread, and a search that is too long for a frame is spread over several — but it is still the frame's thread that does it.
3. **Search somewhere else.** ``GOAPPlanScheduler`` takes requests from the thread that cannot wait, runs a few at a time on background tasks, most pressing first, and keeps the answers until they are asked for. This article is about that.

## Searching off the frame's thread

A scheduler is made for the ids you know your agents by and for what the work returns. Here the work is a search, and the answer its ``GOAPSearchReport``:

```swift
typealias Move = BasicAction<BooleanWorldState>

let scheduler = GOAPPlanScheduler<Int, GOAPSearchReport<Move>>(maxConcurrentSearches: 3)

// When a villager needs a plan. Returns at once.
scheduler.submitSearch(
    for: villager.id,
    priority: villager.isOnScreen ? .high : .background,
    from: villager.state, goal: villager.goal, actions: moves
)
```

The answers are collected once a frame. ``GOAPPlanScheduler/drainCompleted()`` has to be awaited, so a frame's update that cannot wait does it in a task:

```swift
Task { @MainActor in
    for answer in await scheduler.drainCompleted() {
        village.take(answer.output, for: answer.id)
    }
}
```

**An answer can be late.** It says what was true of the state the request was made from, and the world has had a frame or two to move since. Before following a plan that has come back, ask it where it stands now:

```swift
func take(_ report: GOAPSearchReport<Move>, for id: Int) {
    guard let plan = report.plan,
          let step = plan.resumeIndex(from: villagers[id].state, goal: villagers[id].goal) else {
        // No plan, or one the world has left behind: ask again from here.
        return
    }
    villagers[id].follow(plan, from: step)
}
```

## A crowd of agents

A ``GOAPAgent`` already does the asking where it stands, at every update. What it needs is a way to leave the searching to somebody else, and that is an update that does not search:

```swift
let update = agent.update(observing: state, searching: false)
```

Such an update does everything an update does except search. It moves the plan on when a step is done, falls back when progress is undone, ends an action the world has overtaken, and uses every answer the agent remembers. Where it would have searched, it does not, and ``GOAPAgent/hasUnansweredSearches`` says so. The searches are then run by updating a copy of the agent somewhere else, which is what ``GOAPPlanScheduler/submitUpdate(for:priority:revision:of:observing:elapsed:)`` asks for. What comes back is a ``GOAPAgentTurn``: the agent as that update left it, and what the update said.

```swift
struct Guard {
    var agent: GOAPAgent<Move>
    var state: BooleanWorldState
    var isAway = false          // sent to the scheduler, not yet back
}

@MainActor
final class Garrison {
    var guards: [Guard]
    let scheduler = GOAPPlanScheduler<Int, GOAPAgentTurn<Move>>(maxConcurrentSearches: 3)

    init(guards: [Guard]) {
        self.guards = guards
    }

    func frame() {
        for index in guards.indices where !guards[index].isAway {
            let update = guards[index].agent.update(observing: guards[index].state, searching: false)
            act(on: update, for: index)
            if guards[index].agent.hasUnansweredSearches {
                scheduler.submitUpdate(for: index, of: guards[index].agent, observing: guards[index].state)
                guards[index].isAway = true
            }
        }
        Task {
            for answer in await scheduler.drainCompleted() {
                guards[answer.id].agent = answer.output.agent
                guards[answer.id].isAway = false
                act(on: answer.output.update, for: answer.id)
            }
        }
    }

    func act(on update: GOAPAgentUpdate<Move>, for index: Int) {
        // Stop `update.ended`, begin `update.started`, carry on with `update.current`.
    }
}
```

Three things to know about it.

- **An agent that is away is left alone.** The copy you kept and the copy being updated cannot be put together again, so until the answer comes do not update the one you kept, report a failure to it or change its goals. Carry on with the action it last gave you, if it gave you one. Time that passes meanwhile goes into `elapsed` at its first update back home.
- **Nothing is begun on a guess.** An update that could not ask about a goal does not take up another in its place: an agent with a plan keeps it, and one without reports `.stuck` until the answer comes. The update on the worker is the rest of the one at home: together they leave the agent exactly where a single update that searched would have — the same goal, the same plan, the same step, the same bans — a frame or two later.
- **An action whose plan is over ends at once.** The update at home announces what it knows: an action ended, a plan fallen back to an earlier step. If the update on the worker then comes back to the very action the first one ended, the agent says to begin it again. An agent that searches for itself would have carried it on without a word; one that may not search cannot know that it will. That is the one thing you will see done differently, and inertia does not count it: an action come back to in the same moment has, to the agent's clock, been running all along.

An agent that must not wait even a frame — the one the player is looking at — can go on searching for itself, with a time budget. The two ways mix freely: `searching` is decided at each update.

## What becomes of a request

**One request for each id.** A request for an id that already has one takes its place. The older one is given up — dropped if it was waiting, told to stop if it was running, thrown away if its answer had not been collected — and the scheduler hands out no answer to it. So it is safe to ask again whenever an agent's situation changes. Asking again every frame for the sake of it is not a good idea: a request that replaces one already running starts over, and a search that takes two frames would never end.

**The most pressing first.** Waiting requests are taken up by ``GOAPPlanPriority``, highest first, and among equals in the order they came. A request that replaces a waiting one keeps its place in that order. Nothing already running is interrupted.

**Giving up.** ``GOAPPlanScheduler/cancel(for:)`` gives up whatever an id has — for an agent that has left the game — and ``GOAPPlanScheduler/cancelAll()`` everything, at the end of a level. A scheduler that is let go begins nothing more and tells the work in hand to stop.

`submit`, `cancel(for:)` and `cancelAll()` return at once, from any thread. What one thread asks for is done in the order it asked, a `drainCompleted()` among them, so an answer is put out only if, when the scheduler comes to that call, it is still the answer to the latest request for its id. The answers reach you a moment after that, though: if you ask again or cancel while a collection of yours is on its way, it can still bring the older answer. The pattern above cannot — an agent that is away is not asked about again — and anything looser should give each request a `revision`, a frame number or a count, which comes back with the answer, and look at it on receipt.

## Workers

**How many.** Each request being worked on takes one thread of Swift's pool for as long as it runs, and the pool has one for each core. `maxConcurrentSearches` is 2 unless you say otherwise; on a machine with cores to spare, one or two fewer than `ProcessInfo.processInfo.activeProcessorCount` leaves room for everything else. `taskPriority: .utility` keeps the workers out of the way of whatever draws the frame. Keep it below `.high`, and the workers fewer than the cores: the scheduler's own task runs at `.high`, and with nothing left to run on it can neither take a request nor hand out an answer until a worker finishes.

**How long.** A limit on one search is the planner's: `maxNodes`, or a time budget, which counts from when the search begins, not from when it was asked for. A request that is given up stops within 64 expanded states, because `submitSearch` and `submitUpdate` tell the planner to watch for its task being cancelled.

**A list, not a closure that hands out one.** Searches on several threads can share one list of actions: four at once over one list take about 7% longer each than one alone. A closure that returns one and the same array (`actionsFor: { _ in actions }`) is different. Every state a search expands is handed a reference to that array, which is a count kept in the array and written by every thread at once: four `plan` calls at once then take nine to ten times as long as one. A `search` or an agent's update, which do more for each state, take a quarter to a third longer. Both were measured when the search stopped taking references to a list (#44). Where the actions do not depend on the state, give the planner or the agent the list.

**A start state of its own.** That 7% is for facts that are yes or no. A `RichWorldState` with numbers keeps them in storage that copies of the state share until one of them writes a number, and every state a search reaches begins as a copy of the one before. Searches at once from copies of one state therefore write to one count: on a problem of 30 flags and 6 numbers, four at once take 76 µs each where one alone takes 35 µs. A schema with text facts shares further: until a text is written, the list of a state's strings is the same list in every state, even in states that were built apart.

``WorldState/unshared()`` gives a state equal to the one asked, in storage of its own — the numbers, the list of strings and the strings in it — and a search from it shares none of that with a search from any other: the four then take 39 µs each. `submitSearch` and `submitUpdate` ask for it on the worker, so a crowd sent to the scheduler needs nothing done. Work of your own that plans from a state it was handed should ask once, on the thread that will search:

```swift
scheduler.submit(for: npc.id) { [state = npc.state] in
    planner.plan(from: state.unshared(), goal: goal, actions: actions)
}
```

It costs an allocation, with text another for the list and one for each string of more than 15 bytes, and nothing for a state that refers to nothing — `BooleanWorldState`, or a `RichWorldState` of at most 64 boolean facts. What it cannot take apart is what the actions hold: a long string in an action's effects belongs to the action, and every state it is written to refers to it, on whatever thread.

**Work of your own.** Anything can be scheduled. `submit` takes a closure, and the scheduler's `Output` is whatever it returns. The closure runs in a task that is cancelled when the request is given up, so a planner inside it should have ``GOAPPlanner/stopsWhenTaskIsCancelled`` set.

**A cache for each worker.** A ``GOAPSubPlanCache`` is a value and takes no lock, which leaves it nowhere to live between two pieces of work on different threads — except with the worker. Work that takes a ``GOAPPlanWorker`` can keep things there:

```swift
typealias Outcome = Result<GOAPHierarchicalPlan<Move>, GOAPHierarchyError>
let hierarchies = GOAPPlanScheduler<Int, Outcome>(maxConcurrentSearches: 3)

hierarchies.submit(for: villager.id) { worker in
    var planner = GOAPPlanner<BooleanWorldState>()
    planner.stopsWhenTaskIsCancelled = true
    return worker.withState(startingAs: GOAPSubPlanCache<Move>(capacity: 512)) { cache in
        planner.planHierarchically(from: state, goal: goal, tasks: tasks, cache: &cache)
    }
}
```

Each worker has a cache of its own, and each cache knows only what its worker has met.

Hierarchies planned at once over one set of tasks slow each other down more than plain searches do: four at once take 3.8 µs for each plan where one alone takes 1.8 µs, and 2.7 µs against 1.4 µs with a cache for each worker ([#47](https://github.com/ultrainfinity/SwiftGOAP/issues/47)). About half of that is the system's allocator: a hierarchical plan is a few short searches, each with a table, a queue and a plan to allocate, and with `MallocNanoZone=1` in the environment the four take 2.6–2.7 µs each. Some of the rest is the tasks, which every plan made from them refers to. Give the tasks as lists where they do not depend on the state — `tasks:`, and `children:` for a sub-planner — and a level's search only reads them, unless a task has had to be left out after a failed expansion; `tasksFor:` and `childrenFor:` have every state the search expands make a list of its own.

## What it costs

Measured by the benchmark suite on an Apple M4, three workers:

| | |
|---|---|
| a request, from asking to the answer, for work that takes no time | 7 µs |
| a frame for 2000 agents whose searches take 800 states, every agent searching in its update | 2.7 ms |
| the same frame with the searches sent to the scheduler and waited for | 1.0 ms |
| what the frame's own thread spends on it | 0.9 ms |
| searches over numbers asked of the scheduler, every request from a copy of one state: one answered every | 19 µs |
| without the scheduler: a search of 1024 states alone, and on each of four threads at once over one list | 40 µs, 43 µs |
| without the scheduler: a plan over numbers alone, on each of four threads from copies of one state, and from the state unshared | 35 µs, 76 µs, 39 µs |

A request costs about what a search of 180 states on `BooleanWorldState` does, so a search smaller than that is better made at home; nothing here is worth doing for a crowd whose frames are already quick. Where the searches are what a frame is spent on, the frame's own thread is left with the updates, and the searches get done on however many cores you give them.

``GOAPPlanScheduler/statistics()`` says how it is going. Requests that keep `waiting` growing are more than the workers can keep up with: lower the priority of whoever can wait, or ask less often.

## Topics

### Scheduling

- ``GOAPPlanScheduler``
- ``GOAPPlanPriority``
- ``GOAPPlanWorker``
- ``GOAPAgentTurn``
