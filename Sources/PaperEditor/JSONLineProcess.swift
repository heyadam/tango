import Foundation

/// A program spoken to in lines of JSON over its pipes: the assistant's Node program, and the
/// Codex and Antigravity programs (`ProcessTransport`, `CodexTransport`, `AntigravityTransport`).
/// Messages arrive on the main actor; the line closes once the program has exited and
/// everything it wrote has been read, so its last messages are never lost to the exit.
final class JSONLineProcess {
    /// Each line the program wrote that is a JSON object.
    var onLine: (([String: Any]) -> Void)?
    /// Called once when the program has ended: its exit code, and the last of what it wrote
    /// to standard error.
    var onClose: ((_ status: Int32, _ errors: String) -> Void)?
    /// Runs on the process's termination handler even if `JSONLineProcess` is released before exit.
    var onProcessExit: (@Sendable () -> Void)?

    private var process: Process?
    private var input: FileHandle?
    private var stdout: Pipe?
    private var stderr: Pipe?
    private let errors = LineBuffer()
    /// Writes go out one at a time, off the main thread: a message with pictures is megabytes,
    /// and a pipe the other end is slow to read would otherwise stop the app.
    private let writer = DispatchQueue(label: "tango.assistant.stdin")

    var isRunning: Bool { process?.isRunning == true }

    /// Starts the program and wires its three pipes.
    func launch(_ executable: URL, arguments: [String], in directory: URL?, environment: [String: String]?) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        if let environment { process.environment = environment }
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        let ending = Ending(grace: ProcessTransport.drainGrace) { [weak self] status in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.closed(status: status) }
            }
        }
        let lines = LineBuffer()
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                // The end of the pipe: a handler left in place is called again at once, forever.
                handle.readabilityHandler = nil
                ending.end()
                return
            }
            let complete = lines.append(data)
            guard !complete.isEmpty else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    for line in complete {
                        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                        self?.onLine?(object)
                    }
                }
            }
        }
        let errors = self.errors
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { errors.keep(data) }
        }
        let onExit = self.onProcessExit
        process.terminationHandler = { finished in
            onExit?()
            ending.exit(finished.terminationStatus)
        }
        // Writing to a helper that has just died must be an error, not the end of the app.
        signal(SIGPIPE, SIG_IGN)
        do {
            try process.run()
        } catch {
            self.onProcessExit = nil
            throw error
        }
        self.onProcessExit = nil
        ProcessTransport.track(process)
        self.process = process
        self.stdout = stdout
        self.stderr = stderr
        input = stdin.fileHandleForWriting
    }

    private func closed(status: Int32) {
        stdout?.fileHandleForReading.readabilityHandler = nil
        stderr?.fileHandleForReading.readabilityHandler = nil
        stdout = nil
        stderr = nil
        if let process { ProcessTransport.untrack(process) }
        process = nil
        input = nil
        onClose?(status, errors.text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func send(_ object: [String: Any]) {
        guard let input, isRunning, var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(0x0A)
        let packet = data
        writer.async { try? input.write(contentsOf: packet) }
    }

    /// Closes the program's input and asks it to stop, killing it if it has not after a moment.
    func stop() {
        if let input {
            // After whatever is still being written.
            writer.async { try? input.close() }
        }
        if let process { ProcessTransport.end(process, grace: ProcessTransport.stopGrace) }
        input = nil
    }

    isolated deinit {
        stdout?.fileHandleForReading.readabilityHandler = nil
        stderr?.fileHandleForReading.readabilityHandler = nil
        if let input { writer.async { try? input.close() } }
        if let process { ProcessTransport.end(process, grace: ProcessTransport.stopGrace) }
    }
}
