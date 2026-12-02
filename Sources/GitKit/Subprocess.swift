import Foundation

/// Spawns a command-line tool and collects its output. Task cancellation terminates the process.
enum Subprocess {
    struct LaunchFailed: Error {}

    /// Apps launched from Finder get a minimal PATH, so the usual install directories are searched too.
    static let searchPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", NSHomeDirectory() + "/.local/bin"]

    static var pathVariable: String {
        ([ProcessInfo.processInfo.environment["PATH"]].compactMap { $0 } + searchPaths).joined(separator: ":")
    }

    static func findTool(_ name: String) -> String? {
        pathVariable.split(separator: ":").map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    struct Result: Sendable {
        let stdout: Data
        let stderr: Data
        let status: Int32
    }

    static func run(_ executable: String, _ arguments: [String], in directory: URL,
                    environment: [String: String], input: Data? = nil) async throws -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = environment
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let stdin = input.map { _ in Pipe() }
        process.standardInput = stdin ?? FileHandle.nullDevice
        // A cancel that lands before run() would find nothing to terminate: the launch checks it under the same lock.
        let lock = NSLock()
        nonisolated(unsafe) var cancelled = false

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                // Drain both pipes off-thread before waiting, otherwise large outputs fill the pipe buffer and deadlock.
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try lock.withLock {
                            try process.run()
                            if cancelled { process.terminate() }
                        }
                    } catch { cont.resume(throwing: LaunchFailed()); return }
                    if let stdin, let input {
                        DispatchQueue.global().async {
                            try? stdin.fileHandleForWriting.write(contentsOf: input)  // a failed write surfaces as the tool's own error
                            try? stdin.fileHandleForWriting.close()
                        }
                    }
                    nonisolated(unsafe) var stderr = Data()  // written once, read after group.wait()
                    let group = DispatchGroup()
                    group.enter()
                    DispatchQueue.global().async { stderr = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                    let stdout = out.fileHandleForReading.readDataToEndOfFile()
                    group.wait()
                    process.waitUntilExit()
                    cont.resume(returning: Result(stdout: stdout, stderr: stderr, status: process.terminationStatus))
                }
            }
        } onCancel: {
            lock.withLock {
                cancelled = true
                if process.isRunning { process.terminate() }
            }
        }
    }
}
