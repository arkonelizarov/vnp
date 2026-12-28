import Darwin
import Foundation
import VNPCore

/// VNP without an icon or a window, started by Claude with `--mcp` to talk over standard input and output. It opens no
/// port. It never starts the app's model, which would install the extension, connect and end other copies.
@MainActor
enum MCPMode {
    private static let mark = "VNP_MCP_WORKER"
    private static var sources: [any DispatchSourceProtocol] = []

    /// Claude Code ends its servers by force after half a second. In the middle of a switch that would leave the Mac without
    /// its VPN, so the work is done by a second process, which finishes what it has begun and then ends by itself.
    static func run() -> Never {
        guard MCPRequest.isRight(CommandLine.arguments) else {
            FileHandle.standardError.write(Data("VNP: --mcp takes no other arguments.\n".utf8))
            exit(EX_USAGE)
        }
        if getenv(mark) == nil, let worker = startWorker() {
            var status: Int32 = 0
            while waitpid(worker, &status, 0) < 0, errno == EINTR {}
            exit(status == 0 ? 0 : 1)
        }
        work()
    }

    private static func startWorker() -> pid_t? {
        guard let program = Bundle.main.executablePath else { return nil }
        var attributes: posix_spawnattr_t?, files: posix_spawn_file_actions_t?
        posix_spawnattr_init(&attributes)
        posix_spawn_file_actions_init(&files)
        defer { posix_spawnattr_destroy(&attributes); posix_spawn_file_actions_destroy(&files) }
        // Its own session, so that a signal to the group does not reach it, and nothing open but input and output.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        for file in 0...2 as ClosedRange<Int32> { posix_spawn_file_actions_addinherit_np(&files, file) }
        // Tells the second process whom to watch.
        setenv(mark, String(getpid()), 1)
        defer { unsetenv(mark) }
        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup(program), strdup("--mcp"), nil]
        defer { arguments.forEach { free($0) } }
        var worker: pid_t = 0
        return posix_spawn(&worker, program, &files, &attributes, &arguments, environ) == 0 ? worker : nil
    }

    private static func work() -> Never {
        // Someone who no longer listens is noticed when writing.
        signal(SIGPIPE, SIG_IGN)
        // Whatever macOS prints must not get between the messages.
        let output = dup(STDOUT_FILENO)
        dup2(STDERR_FILENO, STDOUT_FILENO)

        func info(_ key: String) -> String { Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "" }
        let bundleID = Bundle.main.bundleIdentifier ?? "", app = Bundle.main.bundleURL, program = Bundle.main.executableURL ?? app
        let version = info("CFBundleShortVersionString"), build = info("CFBundleVersion")
        let access = ClaudeAccess(team: info("VNPTeam"), bundleID: bundleID)
        let client = ConfigClient(service: info("VNPService"), extensionID: bundleID + ".network", team: info("VNPTeam"))
        let control = ClaudeControl(board: SystemSwitchboard(client: client), mayUse: { access.isOn }, isUpToDate: {
            guard let now = AppInfo(app: app) else { return false }
            return now.identifier == bundleID && now.version.description == version && String(now.build) == build
        }, lock: { await SwitchLock.wait(for: program, within: $0) })
        let server = MCPServer(version: version) { await control.answer($0) }

        let end: @MainActor @Sendable () async -> Void = {
            await control.finish()
            exit(0)
        }
        // Asked to end, or the process that Claude started is gone.
        let parent = getenv(mark).flatMap { pid_t(String(cString: $0)) } ?? getppid()
        sources = [DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)]
        for number in [SIGINT, SIGTERM, SIGHUP] {
            signal(number, SIG_IGN)
            sources.append(DispatchSource.makeSignalSource(signal: number, queue: .main))
        }
        for source in sources {
            source.setEventHandler { @Sendable in Task { await end() } }
            source.resume()
        }
        // It may have ended before anyone watched it.
        if getppid() != parent { Task { await end() } }

        let inbox = Inbox()
        Task {
            let input = Input()
            while let line = await input.next() { await inbox.put(line) }
            inbox.close()
        }
        // One message after the other.
        Task {
            while let line = await inbox.next() {
                if let answer = await server.answer(line), !inbox.isCurrentTakenBack, !write(answer + [0x0A], to: output) { break }
            }
            await end()
        }
        // Not `dispatchMain`, after which the main queue would leave the main thread.
        while true { CFRunLoopRun() }
    }

    /// Reads on a queue of its own, because waiting there blocks it.
    private final class Input: @unchecked Sendable {
        // Only used on the queue.
        private let reader = LineReader { MCPMode.read() }
        private let queue = DispatchQueue(label: "VNP.input")

        func next() async -> LineReader.Line? {
            await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: self.reader.next()) } }
        }
    }

    nonisolated private static func read() -> Data {
        var bytes = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = Darwin.read(STDIN_FILENO, &bytes, bytes.count)
            if count >= 0 { return Data(bytes.prefix(count)) }
            guard goesOn(STDIN_FILENO, POLLIN) else { return Data() }
        }
    }

    nonisolated private static func write(_ data: Data, to file: Int32) -> Bool {
        var rest = data[...]
        while !rest.isEmpty {
            let count = rest.withUnsafeBytes { Darwin.write(file, $0.baseAddress, $0.count) }
            if count >= 0 { rest = rest.dropFirst(count) } else if !goesOn(file, POLLOUT) { return false }
        }
        return true
    }

    /// After a failed call: whether to try again. Claude may have set its end so that calls do not wait.
    nonisolated private static func goesOn(_ file: Int32, _ event: Int32) -> Bool {
        if errno == EINTR { return true }
        guard errno == EAGAIN else { return false }
        var wanted = pollfd(fd: file, events: Int16(event), revents: 0)
        return poll(&wanted, 1, -1) >= 0 || errno == EINTR
    }
}
