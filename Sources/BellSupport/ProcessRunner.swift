import Foundation

public struct ProcessOutput: Sendable {
    public let exitCode: Int32
    public let standardOutput: Data
    public let standardError: String
}

extension ProcessOutput {
    /// What the command printed, trimmed: a branch, a hash, a list of lines.
    public var printed: String {
        String(decoding: standardOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum ProcessRunnerError: Error, Sendable, Equatable {
    case launchFailed(String)
    case timedOut
}

/// Runs a short-lived child process without a shell. Arguments are passed as an array,
/// so nothing from a path or session name can become a command.
public enum ProcessRunner {
    public static func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        timeout: TimeInterval = 10,
        currentDirectory: URL? = nil,
        inputFile: URL? = nil
    ) async throws -> ProcessOutput {
        // Cancelling the calling task stops the child and throws `CancellationError`.
        let handle = ProcessHandle()
        let output: ProcessOutput
        do {
            output = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    DispatchQueue.global(qos: .utility).async {
                        continuation.resume(with: Result {
                            try runBlocking(executable, arguments, environment, timeout, currentDirectory, inputFile, handle)
                        })
                    }
                }
            } onCancel: {
                handle.terminate()
            }
        } catch where Task.isCancelled {
            throw CancellationError()
        }
        try Task.checkCancellation()
        return output
    }

    private static func runBlocking(
        _ executable: URL,
        _ arguments: [String],
        _ environment: [String: String]?,
        _ timeout: TimeInterval,
        _ currentDirectory: URL?,
        _ inputFile: URL?,
        _ handle: ProcessHandle
    ) throws -> ProcessOutput {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        if let environment { process.environment = environment }
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        let input = try inputFile.map { try FileHandle(forReadingFrom: $0) }
        defer { try? input?.close() }
        process.standardInput = input ?? FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw ProcessRunnerError.launchFailed(error.localizedDescription)
        }
        handle.attach(process)

        let killer = DispatchWorkItem { handle.timeOut() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)

        // Both pipes drain as data comes, so a child filling one cannot block on it. The
        // run ends when the child does: a background process it left behind (a git hook's,
        // a login shell's) may hold the pipes open for good.
        let outBox = DataBox()
        let errBox = DataBox()
        let drained = DispatchGroup()
        drain(outPipe, into: outBox, group: drained)
        drain(errPipe, into: errBox, group: drained)
        process.waitUntilExit()
        killer.cancel()
        if drained.wait(timeout: .now() + pipeGrace) == .timedOut {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
        }
        let out = outBox.data

        // Only our own timer makes a timeout: a crash or a kill from elsewhere is a failed
        // run, its signal in the exit code.
        if process.terminationReason == .uncaughtSignal && handle.didTimeOut {
            throw ProcessRunnerError.timedOut
        }
        return ProcessOutput(
            exitCode: process.terminationStatus,
            standardOutput: out,
            standardError: String(decoding: errBox.data, as: UTF8.self)
        )
    }

    /// How long the pipes may stay open after the child exits, for its last output.
    static let pipeGrace: TimeInterval = 1

    private static func drain(_ pipe: Pipe, into box: DataBox, group: DispatchGroup) {
        group.enter()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                group.leave()
            } else {
                box.append(chunk)
            }
        }
    }

    /// How long a child gets to exit on SIGTERM before SIGKILL.
    static let killGrace: TimeInterval = 2

    /// SIGTERM, then SIGKILL if it is still running after `killGrace`: a child that
    /// ignores the first would otherwise hold its caller until it ends on its own.
    fileprivate static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + killGrace) {
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }
}

/// Lets a cancelled task stop its child, even one that has not started yet.
private final class ProcessHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    private var timedOut = false

    var didTimeOut: Bool { lock.withLock { timedOut } }

    func attach(_ process: Process) {
        lock.withLock {
            self.process = process
            if cancelled { ProcessRunner.stop(process) }
        }
    }

    func terminate() {
        lock.withLock {
            cancelled = true
            if let process { ProcessRunner.stop(process) }
        }
    }

    /// The timeout ran out: stops the child, and the run says so.
    func timeOut() {
        lock.withLock {
            guard let process, process.isRunning else { return }
            timedOut = true
            ProcessRunner.stop(process)
        }
    }
}

/// Appended to by a pipe's handler while another thread may read it.
private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()

    var data: Data { lock.withLock { bytes } }

    func append(_ chunk: Data) {
        lock.withLock { bytes.append(chunk) }
    }
}
