import Foundation
import XCTest

/// The cases of one randomised test: how many there are, and the generator
/// they are drawn from.
///
/// A test names a seed of its own and a number of cases, and those are what
/// it runs on — the same problems on every machine and every run, which is
/// what CI wants. Two environment variables change that for a longer or a
/// different look:
///
/// - `SWIFTGOAP_FUZZ_ITERATIONS` is the number of cases every such test
///   runs, in place of its own;
/// - `SWIFTGOAP_FUZZ_SEED` is a seed, decimal or `0x…`, that every such
///   test mixes with its own, so that each still draws problems of its own.
///
/// A variable that is set and cannot be read stops the run, rather than
/// leave a long run asked for to pass as the short one.
///
/// When a case fails, the test says once which case it was and how to run
/// exactly that again, `-c release` included if that is how it was built:
///
/// ```
/// SWIFTGOAP_FUZZ_SEED=0x5eed SWIFTGOAP_FUZZ_ITERATIONS=20000 swift test --filter FuzzTests
/// ```
///
/// A case that stops the program — the library does, for a cost below the
/// least allowed, say — gets no such line: nothing runs after it. The test
/// is then the last one the output shows as started, and the variables are
/// the ones the run was given.
///
/// A test that also checks what its cases cover — so many plans, so many
/// goals out of reach — does so only on its own seed and count, through
/// `isStandard`: other draws cover other things.
final class Fuzz {
    typealias Generator = PropertyBasedTests.SplitMix64

    static let environmentSeed: UInt64? = setting("SWIFTGOAP_FUZZ_SEED", "a seed, decimal or 0x…") { text in
        text.lowercased().hasPrefix("0x") ? UInt64(text.dropFirst(2), radix: 16) : UInt64(text)
    }

    static let environmentCases: Int? = setting("SWIFTGOAP_FUZZ_ITERATIONS", "a number of cases, 1 or more") { text in
        Int(text).flatMap { $0 > 0 ? $0 : nil }
    }

    /// What a variable is set to, with `_` allowed between digits; `nil` if
    /// it is not set or is empty. One that is set to something else stops
    /// the run: ignored, it would leave the tests on their own seeds and
    /// counts, passing, with nothing to say the long run never happened.
    private static func setting<Value>(_ name: String, _ kind: String, _ read: (String) -> Value?) -> Value? {
        guard let given = ProcessInfo.processInfo.environment[name], !given.isEmpty else { return nil }
        guard let value = read(given.replacingOccurrences(of: "_", with: "")) else {
            fatalError("\(name) is \"\(given)\", which is not \(kind)")
        }
        return value
    }

    /// Whether the tests run on their own seeds and counts.
    static var isStandard: Bool { environmentSeed == nil && environmentCases == nil }
    var isStandard: Bool { Self.isStandard }

    let cases: Int
    /// The generator as it is before the first case. A test takes a copy
    /// and draws every case from that, one after another.
    let generator: Generator

    private let test: XCTestCase
    private let name: String
    private var current = -1
    private var failuresBefore = 0
    private var hasSaid = false

    init(_ test: XCTestCase, seed: UInt64, cases: Int, function: String = #function) {
        self.test = test
        self.name = "\(type(of: test))/\(function.prefix { $0 != "(" })"
        self.cases = Self.environmentCases ?? cases
        // The test's own seed stirred into the one given, so that two tests
        // do not draw the same problems from it.
        var mixed = Generator(state: (Self.environmentSeed ?? 0) ^ seed &* 0x9E37_79B9_7F4A_7C15)
        self.generator = Self.environmentSeed == nil ? Generator(state: seed) : Generator(state: mixed.next())
    }

    /// Call at the top of each case, with its number.
    func begin(_ index: Int) {
        noteFailure()
        current = index
        failuresBefore = test.testRun?.failureCount ?? 0
    }

    /// Call after the last case, and before anything the test checks about
    /// the cases together — a failure there belongs to no one case.
    func finish() {
        noteFailure()
        current = -1
    }

    /// A test that returns from the middle of a case never gets to `finish`.
    deinit { noteFailure() }

    private func noteFailure() {
        guard current >= 0, !hasSaid, (test.testRun?.failureCount ?? 0) > failuresBefore else { return }
        hasSaid = true
        var settings: [String] = []
        if let seed = Self.environmentSeed { settings.append("SWIFTGOAP_FUZZ_SEED=0x\(String(seed, radix: 16))") }
        if Self.environmentCases != nil { settings.append("SWIFTGOAP_FUZZ_ITERATIONS=\(cases)") }
        // A failure of the optimised build may not be one of the other.
        #if DEBUG
        let build = "swift test"
        #else
        let build = "swift test -c release"
        #endif
        let command = (settings + ["\(build) --filter \(name)"]).joined(separator: " ")
        XCTFail("randomised case \(current) of \(cases) failed first. To run exactly this again: \(command)")
    }
}
