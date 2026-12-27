# ``SwiftGOAP/GOAPPlanScheduler``

## Topics

### Creating a scheduler

- ``init(maxConcurrentSearches:taskPriority:)``

### Asking

- ``submit(for:priority:revision:_:)-2p1q1``
- ``submit(for:priority:revision:_:)-58j2g``
- ``submitSearch(for:priority:revision:from:goal:actions:planner:)``
- ``submitUpdate(for:priority:revision:of:observing:elapsed:)``
- ``cancel(for:)``
- ``cancelAll()``

### Collecting

- ``drainCompleted()``
- ``Completed``

### Watching it work

- ``waitUntilIdle()``
- ``statistics()``
- ``Statistics``
