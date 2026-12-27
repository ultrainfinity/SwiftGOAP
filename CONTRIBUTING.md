# Contributing to SwiftGOAP

Thanks for thinking about contributing. SwiftGOAP is small, focused, and intentionally light on dependencies — that shape is worth preserving. Issues and pull requests are welcome for bug fixes, new features that fit the GOAP scope, and documentation improvements.

## Development setup

Requires Swift 6.0+ (Xcode 16+).

```bash
git clone https://github.com/ultrainfinity/SwiftGOAP.git
cd SwiftGOAP
swift build
swift test
```

## Running tests

```bash
swift test                                              # all 549 tests
swift test --filter FuzzTests                           # the randomised checks of planner, agent and hierarchies
SWIFTGOAP_FUZZ_SEED=0x5eed SWIFTGOAP_FUZZ_ITERATIONS=5000 swift test --filter FuzzTests   # other problems, and more of them
swift test --filter PerformanceTests                    # XCTMeasure baselines (macOS only)
swift test --sanitize=thread --filter "PlanSchedulerTests|AgentDeferredSearchTests"   # the scheduler under the thread sanitizer
swift build -Xswiftc -strict-concurrency=complete       # strict-concurrency check, tests included
swift package generate-documentation --target SwiftGOAP  # the DocC catalog builds without warnings
swift run --package-path Benchmarks SwiftGOAPBenchmarks --smoke   # every benchmark's scenario holds, and the measuring code works
swift run --package-path Benchmarks SwiftGOAPBenchmarks --check-counters Benchmarks/counters.txt   # searches, caches and agents do the work on record
swift run --package-path Tests/NoFoundationLinkCheck     # a client without Foundation links and runs
```

The CI runs the full matrix on every PR — `macOS-15` + `swift:6.0` Linux container, both in debug and release. The Linux job also builds and runs `Tests/NoFoundationLinkCheck`, a client package that never imports Foundation: there such an executable links only the standard library, so a call into libm from SwiftGOAP shows up as a link error. The test target cannot show it, because XCTest brings Foundation along.

### Randomised tests

A number of tests draw their problems from a seeded generator: random actions and goals for the planner, compared with an exhaustive search of their own for the cheapest plan; a world that misbehaves under an agent; hierarchies of sub-planners; states and plans compared with the reference implementations kept in the test target. Each has a seed and a number of cases of its own, so a plain `swift test` runs the same problems on every machine, and CI is not left to chance.

Two environment variables change what the tests built on `Fuzz` (`Tests/SwiftGOAPTests/Support/Fuzz.swift`) run on:

- `SWIFTGOAP_FUZZ_ITERATIONS` — the number of cases each of them runs, in place of its own;
- `SWIFTGOAP_FUZZ_SEED` — a seed, decimal or `0x…`, mixed with each test's own.

A value that cannot be read (`abc`, `1e4`, `0` cases) stops the run with a message instead of quietly giving the usual short one; `_` between digits is allowed, as in `20_000`. The other seeded tests in the target keep to their own seeds whatever is set.

When a case fails, the test adds one more failure that names the case and gives the command that runs exactly that again, with the seed and the count it was run on:

```
randomised case 412 of 5000 failed first. To run exactly this again: SWIFTGOAP_FUZZ_SEED=0x5eed SWIFTGOAP_FUZZ_ITERATIONS=5000 swift test --filter FuzzTests/testWhateverHappensAnAgentOnlyEverDoesWhatItCan
```

The command says `-c release` when that is how the tests were built. A case that stops the program instead of failing — the library does that for a cost below the least allowed, for one — leaves no such line; the test is then the last one the output shows as started, and the variables are the ones the run was given.

Put that command in the bug report or the pull request. A change to the planner, the agent or a state type is worth a longer run on a few seeds before it is sent; a failure found that way is a real one, since nothing the tests assert depends on the seed. What does depend on it — how many of the cases had a plan, how many were out of reach — is checked only on a test's own seed and count.

A new randomised test takes its cases from `Fuzz` in the same way: `let fuzz = Fuzz(self, seed:cases:)`, a copy of `fuzz.generator` to draw from, `fuzz.begin(index)` at the top of each case, `fuzz.finish()` after the last, and whatever it checks about the cases together inside `if fuzz.isStandard`. Without such a check a generator can drift into drawing nothing but trivial cases and the test will go on passing.

## Performance

A change to the planner, the states, the cache or the agent should come with numbers. Record them on `main`, then compare on your branch, on the same machine with nothing else busy:

```bash
swift run -c release --package-path Benchmarks SwiftGOAPBenchmarks --json Benchmarks/before.json
swift run -c release --package-path Benchmarks SwiftGOAPBenchmarks --compare Benchmarks/before.json
```

The comparison calls a benchmark slower or faster only when the samples of the two runs back it, and lists as unclear one whose median moved without that — measure those again before reading anything into them. A nanosecond-scale row can also move by a few percent just because the binary was rebuilt. [Benchmarks/README.md](Benchmarks/README.md) says how the suite measures, what its numbers do not say, and how to add a benchmark.

CI cannot time anything, but it does check what the library does: the nodes every search in the suite expands, the answers the sub-plan cache gives and the searches an agent makes are recorded in `Benchmarks/counters.txt`, and a pull request in which any of them differs fails. They are the same on every machine and in every build. If your change is meant to alter them — the search visits fewer nodes, say — write the file afresh and commit it with the change, and say in the pull request which counts moved and why:

```bash
swift run --package-path Benchmarks SwiftGOAPBenchmarks --write-counters Benchmarks/counters.txt
```

The planner, the agent and `BooleanWorldState` are fast in a client's build because their hot paths are `@inlinable`: the client compiles them for its own types. A function called from the search loop or from `GOAPAgent.update` has to be `@inlinable` too, and what it touches `@usableFromInline`, or the call falls back to generic code that is several times slower — silently. The benchmarks are an ordinary client, so they show it: compare a run with one built with `-Xswiftc -cross-module-optimization`, and the two should agree. Cold code — descriptions, error messages, configuration — stays as it is.

## Code style

- **Swift API Design Guidelines** — descriptive names, no abbreviations, clarity over brevity.
- **Zero runtime dependencies** — the only dev-time dependency is `apple/swift-docc-plugin`. New runtime dependencies need a strong justification.
- **`Sendable` everywhere** — all new public types should conform to `Sendable`. The package builds clean under `-strict-concurrency=complete` and should stay that way.
- **No Foundation imports** — the package is `import`-free for Linux portability. Use stdlib types only.
- **Doc comments on public API** — every public type, method, and property gets a `///` comment that explains intent, not mechanics. Include an example for non-obvious uses.
- **Tests for every behaviour change** — new conditions/effects/strategies should land with at least one unit test and, where relevant, a property-based check.

## Pull request process

1. Fork and create a feature branch from `main` (`feature/your-thing` or `fix/short-description`).
2. Make the change. Keep commits scoped — one logical change per commit.
3. Update `CHANGELOG.md` under `[Unreleased]`.
4. Make sure tests pass locally (`swift test`).
5. Open a PR with a clear summary of *what* changed and *why*. Link related issues.
6. Address review feedback by amending or adding commits (no force-push to a PR branch unless asked).

## Reporting bugs

Open an issue with:
- A minimal reproducible Swift snippet.
- Swift version (`swift --version`) and platform.
- Expected vs. actual behaviour.

## Suggesting features

Open a Discussion (preferred for design-shape questions) or an issue. Reference equivalent features in `stolk/GPGOAP`, `caesuric/mountain-goap`, or `kelindar/goap` when relevant — it makes the trade-off conversation faster.

## License

By contributing, you agree your contributions are licensed under the MIT License, same as the rest of the project.
