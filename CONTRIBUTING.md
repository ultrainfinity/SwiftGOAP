# Contributing to SwiftGOAP

Thanks for thinking about contributing. SwiftGOAP is small, focused, and intentionally light on dependencies — that shape is worth preserving. Issues and pull requests are welcome for bug fixes, new features that fit the GOAP scope, and documentation improvements.

## Development setup

Requires Swift 5.7+ (Swift 6 recommended for strict-concurrency builds).

```bash
git clone https://github.com/ultrainfinity/SwiftGOAP.git
cd SwiftGOAP
swift build
swift test
```

## Running tests

```bash
swift test                                              # all 395 tests
swift test --filter PropertyBasedTests                  # 300 random problems
swift test --filter PerformanceTests                    # XCTMeasure baselines (macOS only)
swift build -Xswiftc -strict-concurrency=complete       # Swift 6 concurrency check
swift package generate-documentation --target SwiftGOAP  # the DocC catalog builds without warnings
swift run --package-path Benchmarks SwiftGOAPBenchmarks --smoke   # every benchmark's scenario holds, and the measuring code works
swift run --package-path Tests/NoFoundationLinkCheck     # a client without Foundation links and runs
```

The CI runs the full matrix on every PR — `macOS-15` + `swift:6.0` Linux container, both in debug and release. The Linux job also builds and runs `Tests/NoFoundationLinkCheck`, a client package that never imports Foundation: there such an executable links only the standard library, so a call into libm from SwiftGOAP shows up as a link error. The test target cannot show it, because XCTest brings Foundation along.

## Performance

A change to the planner, the states, the cache or the agent should come with numbers. Record them on `main`, then compare on your branch, on the same machine with nothing else busy:

```bash
swift run -c release --package-path Benchmarks SwiftGOAPBenchmarks --json Benchmarks/before.json
swift run -c release --package-path Benchmarks SwiftGOAPBenchmarks --compare Benchmarks/before.json
```

The comparison calls a benchmark slower or faster only when the samples of the two runs back it, and lists as unclear one whose median moved without that — measure those again before reading anything into them. A nanosecond-scale row can also move by a few percent just because the binary was rebuilt. [Benchmarks/README.md](Benchmarks/README.md) says how the suite measures, what its numbers do not say, and how to add a benchmark.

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
