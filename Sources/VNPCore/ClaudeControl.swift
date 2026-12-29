import Foundation

/// What Claude may ask for, and what it is told. It gets the servers' names and states, never an address, a key or an
/// error text that could hold one.
@MainActor
public final class ClaudeControl {
    public enum Request: Equatable, Sendable { case status, turnOn(String?), turnOff }

    public struct Shown: Equatable, Sendable {
        public enum State: String, Sendable { case connected, connecting, disconnecting, off }
        public let name: String
        public let state: State
    }

    public struct Answer: Equatable, Sendable {
        public let text: String
        public var servers: [Shown]?
        public var isError = false
    }

    private let board: any Switchboard
    private let mayUse: () -> Bool
    /// Whether the app on the disk is still the one that runs. After an update the extension may refuse this process.
    private let isUpToDate: () -> Bool
    private let lock: (Duration) async -> SwitchLock?
    /// How long Claude waits for an answer. It does not end what has begun: halfway, one server is off and the other not yet on.
    private let limit: Duration
    /// How long a new connection may take before the answer says that it is not there yet.
    private let patience: Duration
    private var work: Task<Answer?, Never>?
    private var isEnding = false

    public init(board: some Switchboard, limit: Duration = .seconds(45), patience: Duration = .seconds(15), mayUse: @escaping () -> Bool,
                isUpToDate: @escaping () -> Bool, lock: @escaping (Duration) async -> SwitchLock?) {
        self.board = board
        self.limit = limit
        self.patience = patience
        self.mayUse = mayUse
        self.isUpToDate = isUpToDate
        self.lock = lock
    }

    public func answer(_ request: Request) async -> Answer {
        guard mayUse() else { return Self.noAccess }
        switch request {
        case .status: return await status("")
        case .turnOn(let name): return await perform { await self.turnOn(name) }
        case .turnOff: return await perform { await self.turnOff() }
        }
    }

    /// Takes no new requests and waits for what has begun, but not for ever: macOS may never answer.
    public func finish(within limit: Duration = .seconds(120)) async {
        isEnding = true
        if let work { _ = await isDone(work, by: .now + limit) }
    }

    // MARK: - What it does

    /// One thing at a time. Says nil when it is done and only the state is left to tell.
    private func perform(_ action: @escaping @MainActor () async -> Answer?) async -> Answer {
        let end = ContinuousClock.now + limit
        if let work, await !isDone(work, by: end) { return Self.busy }
        // Until here nothing has begun, so nothing is promised.
        guard let lock = await lock(limit / 3), !isEnding else { return Self.busy }
        // Waiting took a while.
        guard mayUse() else { return Self.noAccess }
        let new = Task { () -> Answer? in
            defer { withExtendedLifetime(lock) {} }
            return await action()
        }
        work = new
        guard await isDone(new, by: end) else { return await status("Still working on it. Ask for the status in a moment.") }
        if let answer = await new.value { return answer }
        return await status("")
    }

    /// Waits without stopping it.
    private func isDone(_ task: Task<Answer?, Never>, by end: ContinuousClock.Instant) async -> Bool {
        let (first, continuation) = AsyncStream<Bool>.makeStream()
        Task { _ = await task.value; continuation.yield(true) }
        let timer = Task { try await Task.sleep(until: end, clock: .continuous); continuation.yield(false) }
        defer { timer.cancel() }
        for await isDone in first { return isDone }
        return false
    }

    private func turnOn(_ wanted: String?) async -> Answer? {
        guard isUpToDate() else { return Answer(text: "VNP was updated. Reconnect this MCP server and try again. Nothing was changed.", isError: true) }
        guard let servers = try? await board.servers() else { return Self.unread }
        let matches = wanted.map { wanted in servers.filter { Self.shown($0.name) == wanted } } ?? servers
        guard let server = matches.first, matches.count == 1 else {
            let text = servers.isEmpty ? "There is no server in VNP yet. The person has to add one in its window."
                : matches.count > 1 && wanted != nil ? "Several servers have this name. Turn the right one on in VNP's window."
                : wanted == nil ? "There are several servers. Say which one, by its name."
                : "There is no server with this name."
            return Answer(text: text, servers: list(servers), isError: true)
        }
        do { try await board.turnOn(server.name) } catch {
            Problem.note(error, while: "Claude could not turn a server on.")
            switch error as? TunnelError {
            case .shouldBeOn: break
            case .serverNotFound: return await failure("Could not find the server. Check the internet connection.")
            default: return await failure("Could not turn it on. VNP's window may say why.")
            }
        }
        let now = await state { $0.first { $0.name == server.name }?.status == .connected }
        guard let state = now?.first(where: { $0.name == server.name }).map(Self.state) else { return Self.unread }
        return switch state {
        case .connected: nil
        case .connecting: Answer(text: "It is turned on but not connected yet. macOS keeps trying. Ask for the status in a moment.", servers: list(now))
        case .disconnecting, .off: Answer(text: "It did not turn on. VNP's window may say why.", servers: list(now), isError: true)
        }
    }

    private func turnOff() async -> Answer? {
        do { try await board.turnOffAll() } catch {
            Problem.note(error, while: "Claude could not turn the servers off.")
            return await failure("Could not turn everything off. Try again, or use VNP's window.")
        }
        guard let now = await state({ $0.allSatisfy { Self.state($0) == .off } }) else { return Self.unread }
        if now.contains(where: \.isOn) { return Answer(text: "It is still on. Someone may have turned it on again.", servers: list(now), isError: true) }
        return nil
    }

    /// The servers as they really are, once `isReached` or at the latest after `patience`.
    private func state(_ isReached: ([Server]) -> Bool) async -> [Server]? {
        let end = ContinuousClock.now + patience
        while true {
            let servers = try? await board.servers()
            if let servers, isReached(servers) { return servers }
            // macOS tells of changes only to the profiles that were loaded before, so they are simply read again.
            guard .now < end, (try? await Task.sleep(for: .milliseconds(250))) != nil else { return servers }
        }
    }

    // MARK: - What it says

    private static let noAccess = Answer(text: "Claude has no access to VNP. The person can allow it in VNP's window with the button Claude access.", isError: true)
    private static let busy = Answer(text: "VNP is still busy with another request. Try again in a moment.", isError: true)
    private static let unread = Answer(text: "Could not read the servers. Open VNP and try again.", isError: true)

    private func failure(_ text: String) async -> Answer {
        Answer(text: text, servers: list(try? await board.servers()), isError: true)
    }

    private func status(_ text: String) async -> Answer {
        guard let servers = try? await board.servers() else { return Self.unread }
        let states = servers.map(Self.state)
        let summary = servers.isEmpty ? "There is no server in VNP yet."
            : states.contains(.connected) ? "The VPN is connected."
            : states.contains(.connecting) ? "The VPN is on but not connected yet."
            : states.contains(.disconnecting) ? "The VPN is turning off."
            : "The VPN is off."
        return Answer(text: text.isEmpty ? summary : text, servers: list(servers))
    }

    private func list(_ servers: [Server]?) -> [Shown]? {
        servers?.map { Shown(name: Self.shown($0.name), state: Self.state($0)) }
    }

    private static func state(_ server: Server) -> Shown.State {
        switch server.status {
        case .connected: .connected
        case .connecting, .reasserting: .connecting
        case .disconnecting: .disconnecting
        // Between two tries of macOS.
        default: server.isOn ? .connecting : .off
        }
    }

    /// The name comes from a file that somebody else may have made, and Claude reads it. So it is one short line without
    /// anything invisible.
    static func shown(_ name: String) -> String {
        let visible = name.unicodeScalars.map { scalar -> Unicode.Scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .spaceSeparator, .privateUse, .surrogate, .unassigned: " "
            // U+2800 is an empty Braille sign.
            default: scalar.properties.isDefaultIgnorableCodePoint || scalar == "\u{2800}" ? " " : scalar
            }
        }
        var short = String.UnicodeScalarView()
        short.append(contentsOf: visible.prefix(64))
        return String(short).split(separator: " ").joined(separator: " ")
    }
}
