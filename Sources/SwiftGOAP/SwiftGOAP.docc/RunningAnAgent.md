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

The agent stores no world state. An action's effects are predictions the planner used to find a route; what counts is the state you observe and pass in. That state has to hold every fact the actions' effects touch, exactly as a state you plan from does.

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

When a new plan begins with the action that is already running, nothing is ended and nothing is started: the agent does not make you restart an animation because a search ran.

If an effect cannot be observed, keep it as a fact in your own state — "I have told the squad" — and set it when the action is done. That fact is the agent's memory.

## Failure

Sometimes an action cannot be carried out and the world looks no different for it: the path is blocked, the door will not open. Tell the agent:

```swift
agent.reportFailure(of: action)
```

The next update ends the action with `.failed`, leaves it out of the agent's plans for ``GOAPAgentPolicy/failureCooldown``, and plans again — so the agent does not plan straight back into what just failed. Each failure in a row doubles the time; completing the action forgives it.

The ban is a safety net. The better fix is to make the failure a fact ("door is locked") that an action's preconditions mention: then the planner reasons about it instead of waiting it out.

## Several goals

Goals are conditions to keep true. A goal that already holds is never pursued; the agent works on the best unsatisfied goal it can plan for — by priority, or by `priority - cost` under ``GoalSelectionStrategy/maxUtility`` — and is ``GOAPAgentStatus/idle`` when every goal holds.

While a plan is running, the choice is looked at again whenever the observed world changes. Under `.priority`, a goal that matters strictly more takes over as soon as it has a plan; a goal of equal or lower priority never interrupts. Under `.maxUtility`, the running goal is worth its priority less what is *left* of its plan, and another goal takes over when it scores higher by more than ``GOAPAgentPolicy/utilitySwitchMargin``.

Priorities can depend on the world. Call ``GOAPAgent/setGoals(_:)`` as often as you like — every frame is fine. A goal is identified by its name, and a plan whose goal is still there simply carries on.

## Not searching more than necessary

When the observed state and the configuration are what they were, an update costs one state comparison. A search runs only when the plan no longer fits, a goal is reached, an action fails, a goal that held stops holding, or something that might take over is worth trying.

A goal with no plan is not searched again until something it depends on changes: new actions, a new planner or a lifted ban cause a search at once; a changed world does too, but no more often than ``GOAPAgentPolicy/retryInterval``. Raise that interval if your state changes every frame for reasons most goals do not care about, such as a position.

## Time and inertia

There is no clock. `update` adds the `elapsed` you pass — 1 by default, so "per update" — to ``GOAPAgent/time``. Pass milliseconds if your frame rate varies. Bans, retries and inertia are all measured in those units.

``GOAPAgent/inertia`` is the least time an action is kept once it has begun. Inside that window the agent does not re-read the world at all: the action does not complete, is not invalidated and is not preempted. Only a failure report or a reset ends it early. Use it where facts flicker — a line-of-sight test that drops out for a frame — so that the agent does not twitch between plans.

## When the agent is stuck

``GOAPAgentStatus/stuck`` means some goal does not hold and none of them has a plan. ``GOAPAgent/diagnostics`` keeps the search report for each:

```swift
if update.status == .stuck {
    for failure in agent.diagnostics.unplannableGoals {
        print(failure.goal, failure.report)
    }
}
```

The ``GOAPSearchReport`` tells an unreachable goal from a search cut short by `maxNodes`, shows how near the actions get, and lists the actions that never applied. `print(agent)` gives a one-line account of what the agent is doing.

## Names

Actions and goals are told apart by `name`. Bans, the "same action carries on" rule and the memory of failed searches all rely on it, so give every action and every goal a distinct name, and let generated actions carry their parameter in theirs ("goTo(armory)").

## Composite actions

A ``GOAPAgent`` does not expand composites: an agent over ``GOAPTask`` hands a `.subPlanner` step to you like any other action, and you can expand it with ``GOAPPlanner/refine(_:from:)`` when you get there.
