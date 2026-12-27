/// What can cut the searches of one call short, and whether it has.
///
/// A planner may be told to stop: after a time, when the task it runs in is
/// cancelled, or when a closure of the caller's says so. None of that is
/// worth asking after every state — reading a clock costs about what
/// expanding a small state does — so it is asked once every `interval`
/// states expanded, counted over the whole call: a hierarchy made of many
/// small searches comes to the question as often as one large search does.
///
/// Once the answer is "stop", it stays: every search still to come in the
/// call ends at once with the same reason, and what was worked out after
/// that point is not kept for later.
@usableFromInline
struct GOAPSearchStop {
    /// States expanded between two looks.
    @usableFromInline static var interval: Int { 64 }

    /// States still to expand before the next look. So large that it is
    /// never used up when there is nothing to look at.
    @usableFromInline var countdown: Int
    /// The reading of `clock` at which time is up.
    @usableFromInline let deadline: UInt64
    @usableFromInline let clock: (@Sendable () -> UInt64)?
    @usableFromInline let shouldStop: (@Sendable () -> Bool)?
    @usableFromInline let watchesTask: Bool
    /// Why the call was stopped, once it has been.
    @usableFromInline var reason: GOAPSearchFailure?

    /// Nothing to stop for.
    @inlinable
    init() {
        countdown = .max
        deadline = .max
        clock = nil
        shouldStop = nil
        watchesTask = false
        reason = nil
    }

    /// `budget` is in the units `clock` counts in, and runs from now.
    @inlinable
    init(
        budget: UInt64?,
        clock: (@Sendable () -> UInt64)?,
        shouldStop: (@Sendable () -> Bool)?,
        watchesTask: Bool
    ) {
        self.shouldStop = shouldStop
        self.watchesTask = watchesTask
        reason = nil
        if let budget, let clock {
            let (deadline, overflowed) = clock().addingReportingOverflow(budget)
            self.deadline = overflowed ? .max : deadline
            self.clock = clock
            // No time at all is no search at all.
            if budget == 0 { reason = .timeLimitReached }
        } else {
            deadline = .max
            self.clock = nil
        }
        if shouldStop != nil || watchesTask {
            // A request to stop may be standing already: look at the first
            // state. The clock was read a moment ago and can wait.
            countdown = 1
        } else {
            // The clock was read for the deadline just now: the next
            // reading is due when `interval` states have been expanded.
            countdown = self.clock == nil ? .max : Self.interval + 1
        }
    }

    /// The same stop taken up again, where it was put down as `deadline`,
    /// `countdown` and `reason` — which is all of it that changes, and all
    /// that somebody who keeps one between searches has to keep.
    @inlinable
    init(
        deadline: UInt64, countdown: Int, reason: GOAPSearchFailure?,
        clock: (@Sendable () -> UInt64)?,
        shouldStop: (@Sendable () -> Bool)?,
        watchesTask: Bool
    ) {
        self.deadline = deadline
        self.countdown = countdown
        self.reason = reason
        self.clock = clock
        self.shouldStop = shouldStop
        self.watchesTask = watchesTask
    }

    /// Asks everything there is to ask. Called when `countdown` runs out.
    @inlinable
    mutating func look() -> GOAPSearchFailure? {
        // Counted down before each state: this is used up before the state
        // after the next `interval`.
        countdown = Self.interval
        if watchesTask, Task.isCancelled {
            reason = .cancelled
        } else if let shouldStop, shouldStop() {
            reason = .cancelled
        } else if let clock, clock() >= deadline {
            reason = .timeLimitReached
        }
        return reason
    }
}
