# Migrating from 0.2 to 0.3

What has to change in code written against 0.2, and what changes by itself.

## Overview

Most code written against 0.2 compiles against 0.3 as it is and plans what it planned. Three things can stop it compiling:

- a `switch` that names every case of ``GOAPSearchFailure`` or ``GOAPHierarchyError``;
- a protocol of your own that ``GOAPAgent`` conforms to through its `update(observing:elapsed:)`;
- a state type of your own that already has a nested type called `Reachability`.

Everything else in this release is new, or is the same answer reached with less work. The few things that behave differently are under <doc:MigratingTo0.3#What-changed-without-a-signature>.

`swift package diagnose-api-breaking-changes v0.2.0` reports six changes. Each is covered below:

| What the comparison reports | What to do |
|---|---|
| `GOAPSearchFailure.timeLimitReached` added as a new enum case | Add the case to an exhaustive `switch`: see <doc:MigratingTo0.3#Two-new-ways-for-a-search-to-end> |
| `GOAPSearchFailure.cancelled` added as a new enum case | The same |
| `GOAPHierarchyError.timeLimitReached` added as a new enum case | The same |
| `GOAPHierarchyError.cancelled` added as a new enum case | The same |
| `GOAPAgent.update(observing:elapsed:)` renamed to `update(observing:elapsed:searching:)` | Nothing for a call. See <doc:MigratingTo0.3#The-agents-update-has-a-third-parameter> |
| `WorldState` has a generic signature change (`Self.Reachability : Sendable`) | Nothing: the new associated type has a default. See <doc:MigratingTo0.3#A-state-type-of-your-own> |

The comparison lists what could break a caller. It does not list what was added with a default, which is the rest of this page.

## Two new ways for a search to end

A planner can now be stopped — after a time, with its task, or on a word of yours (``GOAPPlanner/timeBudget``, ``GOAPPlanner/stopsWhenTaskIsCancelled``, ``GOAPPlanner/shouldStop``) — and a search that was stopped says so. ``GOAPSearchFailure`` has two cases more, and ``GOAPHierarchyError`` the same two with the sub-planner and the depth of the search that was running.

A `switch` that names every case no longer covers them all. Against 0.2:

```swift
func explain(_ failure: GOAPSearchFailure) -> String {
    switch failure {
    case .unreachable: return "no order of the actions reaches the goal"
    case .nodeLimitReached: return "gave up at maxNodes; there may be a plan"
    }
}
```

Against 0.3:

```swift
func explain(_ failure: GOAPSearchFailure) -> String {
    switch failure {
    case .unreachable: return "no order of the actions reaches the goal"
    case .nodeLimitReached: return "gave up at maxNodes; there may be a plan"
    case .timeLimitReached: return "ran out of time; there may be a plan"
    case .cancelled: return "was told to stop; there may be a plan"
    }
}
```

And for a hierarchy:

```swift
func explain(_ error: GOAPHierarchyError) -> String {
    switch error {
    case .noPlan: return "the top level has no plan"
    case .refinementFailed(let subPlanner, _): return "\(subPlanner) has no sub-plan"
    case .inconsistent(let after, _): return "\(after) left the level unworkable"
    case .depthExceeded(let subPlanner, _): return "\(subPlanner) nests too deep"
    case .nodeLimitReached(let subPlanner, _): return "\(subPlanner ?? "the top level") gave up at maxNodes"
    case .timeLimitReached(let subPlanner, _): return "\(subPlanner ?? "the top level") ran out of time"
    case .cancelled(let subPlanner, _): return "\(subPlanner ?? "the top level") was told to stop"
    }
}
```

Both new cases mean what `.nodeLimitReached` means: whether a plan exists is unknown. Code that treats "no plan" as final for `.unreachable` only is right to treat the new cases as it treats `.nodeLimitReached`.

A planner you never told to stop reports neither, with one exception: a ``GOAPAgent`` updated with `searching: false` records `.cancelled` for a search it left for later.

## The agent's update has a third parameter

`update(observing:elapsed:)` is now ``GOAPAgent/update(observing:elapsed:searching:)``. `searching` defaults to `true`, so every call written against 0.2 compiles and does what it did.

`GOAPAgent` is a struct, so nothing overrides its `update`. What can break is a protocol of your own that the agent conforms to:

```swift
protocol Brain {
    associatedtype Action: GOAPAction
    mutating func update(observing state: Action.State, elapsed: Int) -> GOAPAgentUpdate<Action>
}

extension GOAPAgent: Brain {}        // 0.2: conforms. 0.3: does not.
```

A method with a parameter more does not meet the requirement, default or no default. Give the conformance the method the protocol asks for:

```swift
extension GOAPAgent: Brain {
    mutating func update(observing state: State, elapsed: Int) -> GOAPAgentUpdate<Action> {
        update(observing: state, elapsed: elapsed, searching: true)
    }
}
```

A type of your own that wraps an agent and forwards `update` compiles unchanged. It does not offer `searching:` until you add the parameter and pass it through, which is worth doing only if the agents are to be sent to a ``GOAPPlanScheduler``: see <doc:ScalingToCrowds>.

A documentation link to the method by its old name no longer resolves.

## takeActionsOfItsOwn() was never released

`GOAPAgent.takeActionsOfItsOwn()` was on `main` for a few hours between two pull requests and is in neither 0.2 nor 0.3. Code that followed `main` and called it should delete the call. Nothing replaces it: a search no longer takes a reference to its list of actions for every state it expands, so agents on several threads can share one list.

## A state type of your own

``WorldState`` has four requirements more and one associated type. Every one has a default, and a conforming type written against 0.2 needs no change. What each is for, and when to give your own:

- ``WorldState/searchHash`` — the hash a search files a state under. The default is `hashValue`, which is always right and costs a call to `Hasher`. Give your own when the state can mix its words more cheaply; equal states must give equal values.
- ``WorldState/unshared()`` — the state in storage of its own. The default returns the state as it is, which is right for a state that refers to nothing. Give your own when the state holds an array, a dictionary, a set, a long string or an object *and* searches from copies of one state run on several threads at once: the copies otherwise count their references in one place and slow each other down.
- ``WorldState/Reachability``, ``WorldState/reachability(with:)`` and ``WorldState/mayHold(_:in:)`` — what the facts could come to hold, which lets ``GOAPPlanner`` return `nil` without a search for a goal that cannot hold even of that. The default works nothing out, and every search runs as it did. Give your own when goals that nothing delivers are common and the states the actions reach are many. It has to err on one side only: leaving a possibility out makes `plan` return `nil` for a goal that has a plan.

The associated type is what the API comparison calls a change of the protocol's signature. Its default is `Never`.

A nested type called `Reachability` that means something else has to be renamed: it is taken for the associated type, and the state no longer conforms. A `searchHash` of type `UInt64`, or an `unshared()` that returns the state, is taken for the requirement without a word from the compiler: check that it means the same. A member with one of these names and another type is left alone.

## What changed without a signature

- **`plan` does not search for a goal the facts rule out.** Given the actions as a list, it returns `nil` at once for a goal that cannot hold even of everything each fact could come to be, where it used to return `nil` after visiting every state the actions reach, or `maxNodes` of them. No answer changes. ``GOAPPlanner/checksReachability`` set to `false` has it search every time. `search` always searches; with `actionsFor:`, and in a hierarchy, nothing is ruled out beforehand.
- **What a `GOAPAgent` keeps of a goal that was ruled out.** An agent given its actions as a list makes no search for such a goal, so `diagnostics.unplannableGoals` and `lastSearch` show nothing expanded, the start as `closest`, and as `inapplicableActions` the actions that could apply nowhere. `GOAPPlanner.search` gives the full account of such a goal.
- **The same plans, the same statistics.** A search expands the nodes it expanded in 0.2, in the same order, and reports the same ``GOAPSearchStatistics``. Over a list of actions it does so three to fifteen times faster; the changelog has the numbers.
- **A single search holds fewer than 2,147,483,648 states**, and stops the program on reaching that many, where the tables it used before had no limit short of memory. With `maxNodes` at its default of 10,000, or anywhere near it, no search comes within sight of that.

## What is new

Nothing here needs adopting.

- A search can be given a time, or told to stop: ``GOAPPlanner/timeBudget``, ``GOAPPlanner/setTimeBudget(_:clock:)``, ``GOAPPlanner/shouldStop``, ``GOAPPlanner/stopsWhenTaskIsCancelled``. `timeBudget` needs iOS 16, macOS 13, tvOS 16 or watchOS 9; `setTimeBudget(_:clock:)` does the same on any system with a clock of your own. <doc:RunningAnAgent> says what an agent makes of a search that was stopped.
- ``GOAPPlanScheduler`` plans for a crowd away from the thread that runs the game, with ``GOAPPlanPriority``, ``GOAPPlanWorker`` and ``GOAPAgentTurn``: <doc:ScalingToCrowds>.
- ``GOAPAgent/hasUnansweredSearches`` says whether an update left searches undone.
