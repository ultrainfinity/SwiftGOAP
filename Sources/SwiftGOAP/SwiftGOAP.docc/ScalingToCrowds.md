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

**A list of actions each.** Searches on several threads should not read one array of actions: every state a search expands takes hold of the list anew, and that is a count kept in the array, written by every thread at once. Four searches over one list run several times slower than four over a copy each. `submitSearch` and `submitUpdate` make the copy for you. Work of your own should do it inside the work, where `actions.map { $0 }` is enough.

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

## What it costs

Measured by the benchmark suite on an Apple M4, three workers:

| | |
|---|---|
| a request, from asking to the answer, for work that takes no time | 7 µs |
| a frame for 2000 agents whose searches take 800 states, every agent searching in its update | 2.9 ms |
| the same frame with the searches sent to the scheduler and waited for | 1.1 ms |
| what the frame's own thread spends on it | 0.9 ms |

A request costs about what a search of 150 states does, so a search smaller than that is better made at home; nothing here is worth doing for a crowd whose frames are already quick. Where the searches are what a frame is spent on, the frame's own thread is left with the updates, and the searches get done on however many cores you give them.

``GOAPPlanScheduler/statistics()`` says how it is going. Requests that keep `waiting` growing are more than the workers can keep up with: lower the priority of whoever can wait, or ask less often.

## Topics

### Scheduling

- ``GOAPPlanScheduler``
- ``GOAPPlanPriority``
- ``GOAPPlanWorker``
- ``GOAPAgentTurn``
