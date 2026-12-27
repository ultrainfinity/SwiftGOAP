# Running an Agent

Let ``GOAPAgent`` decide, update by update, which action should be running — and keep that decision in step with a world that does not always do what was planned.

## Overview

A planner answers one question: how do I get from here to the goal? An agent that lives in a world has to keep asking it. The action it began may still be under way. The world may have moved on by itself, or moved back. A more urgent goal may have come up. The thing it was about to do may have just failed.

``GOAPAgent`` holds that loop. It is a value that never calls into your code: each frame you hand it the world as you observe it, and it tells you what to stop, what to begin and what to carry on with.

```swift
var agent = GOAPAgent(goals: goals, actions: actions)

func frame() {
    let update = agent.update(observing: world.state)
    if let ended = update.ended     { stop(ended.action, because: ended.reason) }
    if let started = update.started { begin(started) }
    if let current = update.current { perform(current) }
}
```

Because the agent only returns values, it does not care where it lives. Keep it in a `@MainActor` view model, a SpriteKit scene or an actor, and act on the update in whatever isolation you already have:

```swift
@MainActor
final class Sentry {
    private var agent: GOAPAgent<BasicAction<BooleanWorldState>>
    private(set) var world: BooleanWorldState
    private(set) var doing: String?

    init(agent: GOAPAgent<BasicAction<BooleanWorldState>>, world: BooleanWorldState) {
        self.agent = agent
        self.world = world
    }

    func tick() {
        let update = agent.update(observing: world)
        doing = update.current?.name
    }
}
```

## The world is yours

The agent keeps no model of the world. It remembers the last state you showed it, to tell whether anything changed, and the states its searches started from, so as not to repeat them — but it never applies an effect to them. An action's effects are predictions the planner used to find a route; what counts is the state you observe and pass in. That state has to hold every fact the actions' effects touch, exactly as a state you plan from does.

An action is over when the world no longer needs it. Each update the agent asks its plan where it stands — `GOAPPlan.resumeIndex(from:goal:)` — which is the latest point from which the rest of the plan, carried out from the observed state, still reaches the goal. So the agent

- moves on when an action's work shows up in the world, whoever did it;
- skips ahead when the world gets there by itself;
- falls back to an earlier step when progress is undone;
- plans again only when nothing left of the plan fits.

``GOAPAgentUpdate/ended`` says why an action stopped:

- `.completed` — the world has moved past it.
- `.invalidated` — the plan stopped fitting, or the world fell back to an earlier step.
- `.preempted` — another goal took over.
- `.failed` — you reported it.
- `.cancelled` — you reset the agent, or removed the goal the action served.

When a new plan begins with the action that is already running, nothing is ended and nothing is started: the agent does not make you restart an animation because a search ran. That holds when the plan was replaced because it stopped fitting, because you changed the actions, or because another goal took over. A reported failure and a reset always end the action, even if the next plan starts with it again.

So a goal can change with no action event at all. ``GOAPAgentUpdate/goalChanged`` says when ``GOAPAgentUpdate/goal`` is a different goal than before the update; watch it, not `ended`, if you show what the agent is after.

If an effect cannot be observed, keep it as a fact in your own state — "I have told the squad" — and set it when the action is done. That fact is the agent's memory.

## Failure

Sometimes an action cannot be carried out and the world looks no different for it: the path is blocked, the door will not open. Tell the agent:

```swift
agent.reportFailure(of: action)
```

The next update ends the action with `.failed`, leaves it out of the agent's plans for ``GOAPAgentPolicy/failureCooldown``, and plans again — so the agent does not plan straight back into what just failed. Each failure in a row doubles the time, up to ``GOAPAgentPolicy/maxFailureCooldown``; completing the action forgives it. A cooldown of 0 turns banning off; setting both the cooldown and its ceiling to `Int.max` bans a failed action for good.

The ban is a safety net. The better fix is to make the failure a fact ("door is locked") that an action's preconditions mention: then the planner reasons about it instead of waiting it out.

## Several goals

Goals are conditions to keep true. A goal that already holds is never pursued; the agent works on the best unsatisfied goal it can plan for — by priority, or by `priority - cost` under ``GoalSelectionStrategy/maxUtility`` — and is ``GOAPAgentStatus/idle`` when every goal holds.

While a plan is running, the choice is looked at again whenever the observed world changes. Under `.priority`, a goal that matters strictly more takes over once a search finds it a plan; a goal of equal or lower priority never interrupts. Under `.maxUtility`, the running goal is worth its priority less what is *left* of its plan, and another goal takes over when it scores higher by more than ``GOAPAgentPolicy/utilitySwitchMargin``.

Priorities can depend on the world. Call `setGoals(_:)` as often as you like — every frame is fine. A goal is identified by its name, and a plan whose goal is still there simply carries on. Plans the agent has already found are scored again with the new priorities; no search runs because a priority moved.

A goal's conditions can change under its name too. For the built-in states, whose conditions can be compared, the agent notices and plans for the goal afresh (keep NaN out of conditions: it never compares equal). For a state of your own with conditions that are not `Equatable`, it re-reads which goals hold and whether the running plan still reaches its goal, but a goal it found no plan for stays that way until the world changes; call ``GOAPAgent/reconsider()`` after rewriting one.

## Not searching more than necessary

When the observed state and the configuration are what they were, an update costs one state comparison, whether the agent is running, idle or stuck. ``GOAPAgentUpdate/search`` says why a search ran when one did:

- the plan no longer fits, a goal was reached, or an action failed;
- a goal that held stopped holding;
- the world changed while a plan was running, and a goal that could take over was tried;
- you changed the goals, the actions, the strategy or the planner, or called ``GOAPAgent/reconsider()`` or ``GOAPAgent/reset()``;
- a ban ran out;
- a search that had been put off came due.

The agent remembers the last search for each goal together with what it depended on. While the state, the actions, the planner and the bans are what they were, that answer stands — a plan is handed out again, a failure is not retried — and nothing is searched. New actions, a new planner or a change of bans cause a search at once.

A world that merely moved is treated more carefully, since it may have moved for reasons a goal does not care about. A search that found no plan is repeated no more often than ``GOAPAgentPolicy/retryInterval``. A plan that was found keeps standing for its goal for that long, as far as it still fits the world: that is enough to tell whether the goal should take over, and a goal that leads on such a plan is planned for afresh and judged again by the new plan before it does. A plan that no longer fits says nothing, and its goal waits like one without a plan — unless you changed the goals or the strategy in the same update, which may have made it the goal to pursue. Whatever was put off runs when the interval is up, whether or not the world moves again. Raise the interval if your state changes every frame for reasons most goals do not care about, such as a position.

## A time for each update

`maxNodes` keeps a search from running away, but says nothing of how long it takes: that depends on the states, the actions and the machine. Give the agent's planner the time instead, and every update fits it:

```swift
var planner = GOAPPlanner<BooleanWorldState>()
planner.timeBudget = .microseconds(500)
var agent = GOAPAgent(goals: goals, actions: actions, planner: planner)
```

The time is for the update as a whole, however many goals it searches for. A search that has the whole of it and runs out is kept as one that ran out of nodes is: the goal has no plan for now, and the question is asked again when the world moves or the planner is given more time. A search the update came to with its time spent, or nearly, is not held against the goal: it is taken up at the next update. And a goal whose search was stopped stands aside for that update, so that the goals still waiting are asked about first and have the time to themselves — one goal too hard for the time does not starve the ones after it. Nothing is banned for running out of time.

How much to give is a matter of trying. `diagnostics.unplannableGoals` lists the goals with their reports: one that says `.timeLimitReached` and a high count of expanded states is a search that needs more time or a smaller problem; one with few or none only came too late in its update. A budget that is never reached costs nothing to have. The planner reads the clock once for every 64 states it expands, so a search can overrun by the time 64 states take — microseconds for most domains — and a search that ends sooner than that reads it once, when it starts.

`timeBudget` needs iOS 16, macOS 13, tvOS 16 or watchOS 9. On older systems use `setTimeBudget(_:clock:)` with a clock of your own that never goes back. To stop on something other than time, set `shouldStop` — a closure asked at the same moments — or `stopsWhenTaskIsCancelled`. A search stopped that way is no answer at all, and the agent asks again at a later update: the next, or the one after if other goals were kept waiting.

## Time and inertia

There is no clock. `update` adds the `elapsed` you pass — 1 by default, so "per update" — to ``GOAPAgent/time``. Pass milliseconds if your frame rate varies. Bans, retries and inertia are all measured in those units.

``GOAPAgent/inertia`` is the least time an action is kept once it has begun. Inside that window the agent does not re-read the world at all: the action does not complete, is not invalidated and is not preempted. Only a failure report or a reset ends it early. Use it where facts flicker — a line-of-sight test that drops out for a frame — so that the agent does not twitch between plans.

## When the agent is stuck

``GOAPAgentStatus/stuck`` means some goal does not hold and none of them has a plan. ``GOAPAgent/diagnostics`` keeps the report of the failed search for each goal that was tried:

```swift
if update.status == .stuck {
    for failure in agent.diagnostics.unplannableGoals {
        print(failure.goal, failure.report)
    }
}
```

The ``GOAPSearchReport`` tells an unreachable goal from a search cut short by `maxNodes`, shows how near the actions get, and lists the actions that never applied. For a goal that the facts rule out — nothing among the actions could ever bring it about — an agent planning over a list of actions makes no search at all, and the report says so with nothing expanded; `GOAPPlanner.search`, which always searches, gives the full account of such a goal when you want it. Under `.priority` a goal below the one the agent settled on is never searched, so it is not listed. `print(agent)` gives a one-line account of what the agent is doing, and `print(update)` one of what an update decided.

## Names

Actions and goals are told apart by `name`. Bans, the "same action carries on" rule and the memory of failed searches all rely on it, so give every action and every goal a distinct name, and let generated actions carry their parameter in theirs ("goTo(armory)").

## Many agents

An agent searches inside `update`, on whatever thread calls it. Where a crowd's searches are more than a frame has time for, update with `searching: false` — everything but the searching — and hand the agents that ``GOAPAgent/hasUnansweredSearches`` to a ``GOAPPlanScheduler``, which runs their searches on background tasks. <doc:ScalingToCrowds> has the pattern.

## Composite actions

A ``GOAPAgent`` does not expand composites: an agent over ``GOAPTask`` hands a `.subPlanner` step to you like any other action, and you can expand it with ``GOAPPlanner/refine(_:from:)`` when you get there.
