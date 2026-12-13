import Foundation

// A round of samples taken in a process of its own: see
// `measure(_:options:inFreshProcess:progress:)` for why.
//
// The program starts a copy of itself with `--worker`, writes the round's
// order to its standard input as JSON and reads the result from its
// standard output. The copy inherits the environment — the fixed hash seed
// with it — and standard error, where it reports its progress.

let workerFlag = "--worker"

/// What a worker does with its life: read an order, run it, write the
/// result. `benchmarks` is everything this build of the suite knows.
func serveAsWorker(among benchmarks: [Benchmark], progress: (String) -> Void) -> Never {
    let input = FileHandle.standardInput.readDataToEndOfFile()
    guard let order = try? JSONDecoder().decode(RoundOrder.self, from: input) else {
        FileHandle.standardError.write(Data("error: a worker was started without an order it could read\n".utf8))
        exit(2)
    }
    let result = runRound(order, among: benchmarks, progress: progress)
    guard let output = try? JSONEncoder().encode(result) else { exit(2) }
    FileHandle.standardOutput.write(output)
    exit(0)
}

/// Runs `order` in a new copy of `executable` and returns what it found, or
/// says why it could not.
func runInFreshProcess(_ order: RoundOrder, executable: String, arguments: [String]) -> Result<RoundResult, WorkerFailure> {
    guard let request = try? JSONEncoder().encode(order) else { return .failure(.init("the order could not be written")) }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = [workerFlag] + arguments
    let toWorker = Pipe()
    let fromWorker = Pipe()
    process.standardInput = toWorker
    process.standardOutput = fromWorker
    do {
        try process.run()
    } catch {
        return .failure(.init("\(executable) could not be started: \(error.localizedDescription)"))
    }
    // An order is a few kilobytes and the worker reads all of it before it
    // does anything else, so neither side can be left waiting on the other.
    toWorker.fileHandleForWriting.write(request)
    try? toWorker.fileHandleForWriting.close()
    let reply = fromWorker.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        return .failure(.init("the process taking \(order.title) ended with status \(process.terminationStatus)"))
    }
    guard let result = try? JSONDecoder().decode(RoundResult.self, from: reply),
          result.items.map(\.id) == order.items.map(\.id),
          zip(result.items, order.items).allSatisfy({ $0.samples.count == $1.samples }) else {
        return .failure(.init("the process taking \(order.title) did not return what it was asked for"))
    }
    return .success(result)
}

struct WorkerFailure: Error {
    let message: String
    init(_ message: String) { self.message = message }
}
