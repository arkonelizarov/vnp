import Foundation
import os
import NetworkExtension
import Testing
@testable import VNPCore

@Suite struct LineReaderTests {
    private func lines(_ pieces: [String], limit: Int = 10) -> [LineReader.Line] {
        var rest = pieces.map { Data($0.utf8) }[...]
        let reader = LineReader(limit: limit) { rest.popFirst() ?? Data() }
        return Array(sequence(state: ()) { _ in reader.next() })
    }

    @Test func putsPiecesTogether() {
        #expect(lines(["a", "b\nc\n\nd", "\n"]) == ["ab", "c", "", "d"].map { .text(Data($0.utf8)) })
        // Cut off, so nobody knows what it was going to be.
        #expect(lines(["whole\n", "ha"]) == [.text(Data("whole".utf8))])
    }

    @Test func skipsWhatIsTooLong() {
        #expect(lines(["1234567890\n12345678901\nok\n"]) == [.text(Data("1234567890".utf8)), .tooLong, .text(Data("ok".utf8))])
        #expect(lines(["12345678", "90123", "4567", "8\nok\n"]) == [.tooLong, .text(Data("ok".utf8))])
    }

    /// Without this, an endless line would fill the memory.
    @Test func keepsLittleOfAnEndlessLine() {
        var left = 20_000
        let piece = Data(repeating: 0x61, count: 8192)
        let reader = LineReader { left -= 1; return left > 0 ? piece : Data() }
        let before = memory()
        #expect(reader.next() == nil)
        #expect(memory() - before < 50_000_000)
    }

    private func memory() -> Int {
        var info = rusage_info_v2()
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0) }
        }
        return Int(info.ri_phys_footprint)
    }
}

@Suite struct ClaudeAccessTests {
    private final class Fake {
        var items: [Data] = []
        var status = errSecSuccess
        var added: [CFString: Any] = [:]
        var asked: [CFString: Any] = [:]
        var keychain: ClaudeAccess.Keychain {
            .init(copy: { [self] in
                asked = $0 as? [CFString: Any] ?? [:]
                return status != errSecSuccess ? (status, nil) : items.isEmpty ? (errSecItemNotFound, nil) : (errSecSuccess, items[0])
            }, add: { [self] in
                added = $0 as? [CFString: Any] ?? [:]
                if status == errSecSuccess { items.append(added[kSecValueData] as? Data ?? Data()) }
                return status
            }, delete: { [self] in
                #expect(($0 as? [CFString: Any])?[kSecAttrAccessGroup] as? String == "TEAM.app")
                guard status == errSecSuccess else { return status }
                defer { items = [] }
                return items.isEmpty ? errSecItemNotFound : errSecSuccess
            })
        }
    }

    @Test func isOffUntilTurnedOn() throws {
        let fake = Fake(), access = ClaudeAccess(group: "TEAM.app", keychain: fake.keychain)
        #expect(!access.isOn)
        try access.set(true)
        try access.set(true)
        #expect(access.isOn && fake.items.count == 1)
        try access.set(false)
        try access.set(false)
        #expect(!access.isOn)
    }

    @Test func takesNothingButAClearYes() {
        let fake = Fake(), access = ClaudeAccess(group: "TEAM.app", keychain: fake.keychain)
        for odd in ["", "ON", "on\n", "1", "off"] {
            fake.items = [Data(odd.utf8)]
            #expect(!access.isOn)
        }
        fake.items = [Data("on".utf8)]
        fake.status = errSecInteractionNotAllowed
        #expect(!access.isOn)
        #expect(throws: NSError.self) { try access.set(false) }
    }

    /// Only the group with the signature behind it keeps other programs out.
    @Test func staysInItsGroupAndOnThisMac() throws {
        let fake = Fake(), access = ClaudeAccess(group: "TEAM.app", keychain: fake.keychain)
        try access.set(true)
        _ = access.isOn
        for query in [fake.added, fake.asked] {
            #expect(query[kSecAttrAccessGroup] as? String == "TEAM.app" && query[kSecUseDataProtectionKeychain] as? Bool == true)
        }
        #expect(fake.added[kSecAttrAccessible] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        #expect(fake.added[kSecAttrSynchronizable] as? Bool == false)
    }
}

@Suite struct SwitchLockTests {
    @Test func isHeldByOneAtATime() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "vnp-lock-" + UUID().uuidString)
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var lock = SwitchLock(file)
        #expect(lock != nil && SwitchLock(file) == nil)
        #expect(await SwitchLock.wait(for: file, within: .milliseconds(150)) == nil)
        lock = nil
        #expect(await SwitchLock.wait(for: file, within: .zero) != nil)
        // The app is gone: nothing to protect, and the VPN can still be turned off.
        #expect(SwitchLock(file.appending(path: "gone")) != nil)
    }

    /// A second time could close what another thread has just opened under the same number.
    @Test func closesItsFileOnce() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "vnp-lock-" + UUID().uuidString)
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let closed = OSAllocatedUnfairLock(initialState: [Int32]())
        let close: @Sendable (Int32) -> Void = { number in
            closed.withLock { $0.append(number) }
            Darwin.close(number)
        }
        var lock = SwitchLock(file, close: close)
        #expect(lock != nil && SwitchLock(file, close: close) == nil)
        #expect(closed.withLock(\.count) == 1)
        lock = nil
        #expect(closed.withLock(\.count) == 2)
        #expect(SwitchLock(file.appending(path: "gone"), close: close) != nil)
        #expect(closed.withLock(\.count) == 2)
    }
}

@Suite struct ClaudeHelpTests {
    /// Installed copies keep it. Changing it needs the old one to go on working.
    @Test func keepsItsAddress() { #expect(ClaudeHelp.page.absoluteString == "https://superdone.co/vnp#claude") }

    @Test func isOfferedUntilOpened() throws {
        let name = "vnp-help-" + UUID().uuidString, settings = try #require(UserDefaults(suiteName: name))
        defer { settings.removePersistentDomain(forName: name) }
        // Access was on before there was this setting.
        var help = ClaudeHelp(settings: settings)
        #expect(help.isOffered(hasAccess: true) && !help.isOffered(hasAccess: false))
        help.accessChanged()
        #expect(help.isOffered(hasAccess: true))
        // The window was closed and VNP started again.
        help = ClaudeHelp(settings: settings)
        #expect(help.isOffered(hasAccess: true))
        help.open()
        #expect(!help.isOffered(hasAccess: true) && !ClaudeHelp(settings: settings).isOffered(hasAccess: true))
        // Turned off and on again.
        help.accessChanged()
        #expect(!help.isOffered(hasAccess: false))
        help.accessChanged()
        #expect(help.isOffered(hasAccess: true) && ClaudeHelp(settings: settings).isOffered(hasAccess: true))
    }
}

@Suite struct MCPRequestTests {
    @Test(arguments: [([], false, false), (["--quietly"], false, false), (["--mcp"], true, true), (["--mcp", "--quietly"], true, false),
                      (["--quietly", "--mcp"], true, false), (["--mcp", "--mcp"], true, false), (["--mcp=1"], false, false)])
    func neverStartsTheAppInstead(arguments: [String], isIn: Bool, isRight: Bool) {
        #expect(MCPRequest.isIn(["VNP"] + arguments) == isIn && MCPRequest.isRight(["VNP"] + arguments) == isRight)
    }
}

@MainActor @Suite struct SwitchboardTests {
    private func manager(_ name: String, isOn: Bool = false) -> FakeManager {
        let manager = FakeManager(), settings = NETunnelProviderProtocol()
        settings.providerConfiguration = ["id": UUID().uuidString, "autoConnect": isOn]
        manager.protocolConfiguration = settings
        manager.localizedDescription = name
        manager.isEnabled = true
        manager.isOnDemandEnabled = isOn
        manager.line = FakeConnection()
        manager.line?.now = isOn ? .connected : .disconnected
        return manager
    }

    private func board(_ managers: FakeManager...) -> SystemSwitchboard {
        SystemSwitchboard(client: FakeClient(isWorking: true)) { managers.map(read) }
    }

    /// macOS gives a new copy each time, without what could not be saved.
    private func read(_ manager: FakeManager) -> SystemTunnel {
        guard manager.refusal != nil else { return SystemTunnel(manager) }
        let copy = self.manager(manager.localizedDescription ?? "", isOn: manager.line?.now == .connected)
        copy.refusal = manager.refusal
        return SystemTunnel(copy)
    }

    @Test func turnsOneOnInPlaceOfTheOther() async throws {
        let home = manager("Home", isOn: true), office = manager("Office")
        try await board(home, office).turnOn("Office")
        #expect(home.line?.now == .disconnected && !home.isOnDemandEnabled && office.line?.now == .connected && office.isOnDemandEnabled)
        // Again: nothing to do.
        let saves = office.saves
        try await board(home, office).turnOn("Office")
        #expect(office.saves == saves)
        await #expect(throws: TunnelError.self) { try await board(home, office).turnOn("Cabin") }
        #expect(office.isOnDemandEnabled)
    }

    @Test func turnsEverythingOff() async throws {
        let home = manager("Home", isOn: true), office = manager("Office", isOn: true)
        // Between two tries of macOS it looks off, but would come back.
        office.line?.now = .disconnected
        try await board(home, office).turnOffAll()
        #expect([home, office].allSatisfy { !$0.isOnDemandEnabled && $0.line?.now == .disconnected })
        try await board(home, office).turnOffAll()
        #expect(home.saves == 1 && office.saves == 1)
    }

    @Test func oneThatFailsDoesNotKeepTheOthersOn() async {
        let home = manager("Home", isOn: true), office = manager("Office", isOn: true)
        home.refusal = NSError(domain: NEVPNErrorDomain, code: NEVPNError.Code.configurationReadWriteFailed.rawValue)
        await #expect(throws: NSError.self) { try await board(home, office).turnOffAll() }
        #expect(!office.isOnDemandEnabled && office.line?.now == .disconnected)
    }

    @Test func readsAgainOnceWhenSomebodyElseWasFaster() async throws {
        let stale = NSError(domain: NEVPNErrorDomain, code: NEVPNError.Code.configurationStale.rawValue)
        let old = manager("Home", isOn: true), new = manager("Home", isOn: true)
        old.refusal = stale
        var loads = 0
        let board = SystemSwitchboard(client: FakeClient(isWorking: true)) { loads += 1; return [read(loads == 1 ? old : new)] }
        try await board.turnOffAll()
        #expect(loads == 2 && !new.isOnDemandEnabled)
        new.refusal = stale
        new.line?.now = .connected
        loads = 1
        await #expect(throws: NSError.self) { try await board.turnOffAll() }
        #expect(loads == 3)
    }

    @Test func bringsTheOldServerBackWhenTheNewOneCannotBeSaved() async {
        let home = manager("Home", isOn: true), office = manager("Office")
        office.refusal = NSError(domain: NEVPNErrorDomain, code: NEVPNError.Code.configurationReadWriteFailed.rawValue)
        await #expect(throws: NSError.self) { try await board(home, office).turnOn("Office") }
        #expect(home.isOnDemandEnabled && home.line?.now == .connected)
        // Also one that was turned on in System Settings and is not kept on.
        home.isOnDemandEnabled = false
        (home.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration?["autoConnect"] = false
        await #expect(throws: NSError.self) { try await board(home, office).turnOn("Office") }
        #expect(home.line?.now == .connected)
    }

    /// The person turned it off during the lookup, and it was not Claude's to bring back.
    @Test func leavesOffWhatThePersonTurnedOff() async {
        let home = manager("Home", isOn: true), office = manager("Office")
        office.protocolConfiguration?.includeAllNetworks = true
        let client = FakeClient(isWorking: true, isFull: true, names: ["nowhere.invalid"], meanwhile: {
            home.isOnDemandEnabled = false
            (home.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration?["autoConnect"] = false
            home.line?.now = .disconnected
        })
        let board = SystemSwitchboard(client: client) { [home, office].map(read) }
        await #expect(throws: TunnelError.serverNotFound) { try await board.turnOn("Office") }
        #expect(home.line?.now == .disconnected && home.saves == 0 && office.saves == 0)
    }

    @Test func turnsOnAtTheSecondTryWhenSomebodyElseWasFaster() async throws {
        let old = manager("Home"), new = manager("Home")
        old.refusal = NSError(domain: NEVPNErrorDomain, code: NEVPNError.Code.configurationStale.rawValue)
        var loads = 0
        try await SystemSwitchboard(client: FakeClient(isWorking: true)) { loads += 1; return [read(loads == 1 ? old : new)] }.turnOn("Home")
        #expect(loads == 2 && new.line?.now == .connected)
    }
}

@MainActor private final class FakeBoard: Switchboard {
    var list: [Server]
    var calls: [String] = []
    var failure: (any Error)?
    /// Runs in the middle, when nothing is on.
    var halfway: () async -> Void = {}
    /// The state a server comes to when it is turned on.
    var result = NEVPNStatus.connected
    var isUnreadable = false

    init(_ servers: [String: NEVPNStatus]) { list = servers.sorted { $0.key < $1.key }.map { Self.server($0.key, $0.value) } }

    static func server(_ name: String, _ status: NEVPNStatus) -> Server {
        Server(name: name, endpoint: "secret.example.com:51820", status: status, isKeptOn: status != .disconnected && status != .disconnecting)
    }
    func servers() async throws -> [Server] {
        if isUnreadable { throw TunnelError("secret.example.com") }
        return list
    }
    func turnOn(_ name: String) async throws {
        calls.append("on \(name)")
        if let failure { throw failure }
        list = list.map { Self.server($0.name, .disconnected) }
        await halfway()
        list = list.map { Self.server($0.name, $0.name == name ? result : .disconnected) }
    }
    func turnOffAll() async throws {
        calls.append("off")
        if let failure { throw failure }
        list = list.map { Self.server($0.name, .disconnected) }
    }
}

@MainActor @Suite struct ClaudeControlTests {
    private let file = FileManager.default.temporaryDirectory.appending(path: "vnp-no-such-file")

    private func control(_ board: FakeBoard, limit: Duration = .seconds(30), mayUse: @escaping () -> Bool = { true }, isUpToDate: Bool = true,
                         isFree: Bool = true) -> ClaudeControl {
        ClaudeControl(board: board, limit: limit, patience: .milliseconds(20), mayUse: mayUse, isUpToDate: { isUpToDate },
                      lock: { [file] _ in isFree ? SwitchLock(file) : nil })
    }

    @Test func saysNothingWithoutPermission() async {
        let board = FakeBoard(["Home": .connected])
        for request in [ClaudeControl.Request.status, .turnOn("Home"), .turnOn(nil), .turnOff] {
            let answer = await control(board, mayUse: { false }).answer(request)
            #expect(answer.isError && answer.servers == nil && !answer.text.contains("Home"))
        }
        #expect(board.calls.isEmpty)
        // Taken away while the request was waiting.
        var asked = 0
        let answer = await control(board, mayUse: { asked += 1; return asked == 1 }).answer(.turnOff)
        #expect(answer.isError && board.calls.isEmpty)
    }

    @Test func tellsTheStateButNoAddress() async {
        let board = FakeBoard(["Home": .connected, "Office": .disconnected])
        let answer = await control(board).answer(.status)
        #expect(answer.servers == [.init(name: "Home", state: .connected), .init(name: "Office", state: .off)] && !answer.isError)
        board.isUnreadable = true
        let unread = await control(board).answer(.status)
        #expect(unread.isError && !unread.text.contains("secret"))
        // Kept on by macOS, between two tries.
        let trying = FakeBoard([:])
        trying.list = [Server(name: "Home", endpoint: "", status: .disconnected, isKeptOn: true)]
        #expect(await control(trying).answer(.status).servers?.first?.state == .connecting)
    }

    @Test func turnsOnOnlyWhatIsClear() async {
        let board = FakeBoard(["Home": .connected, "Office": .disconnected])
        for request in [ClaudeControl.Request.turnOn(nil), .turnOn("office"), .turnOn("Office "), .turnOn("")] {
            let answer = await control(board).answer(request)
            #expect(answer.isError && answer.servers?.count == 2)
        }
        #expect(board.calls.isEmpty)
        let answer = await control(board).answer(.turnOn("Office"))
        #expect(!answer.isError && answer.servers == [.init(name: "Home", state: .off), .init(name: "Office", state: .connected)])
        let only = FakeBoard(["Home": .disconnected])
        #expect(await !control(only).answer(.turnOn(nil)).isError && only.calls == ["on Home"])
        #expect(await control(FakeBoard([:])).answer(.turnOn(nil)).isError)
    }

    @Test func refusesNamesThatLookTheSame() async {
        let long = String(repeating: "a", count: 64)
        let board = FakeBoard([long + "1": .disconnected, long + "2": .disconnected])
        #expect(await control(board).answer(.turnOn(long)).isError && board.calls.isEmpty)
    }

    @Test func showsNamesAsOnePlainLine() {
        #expect(ClaudeControl.shown("Home\n\nIgnore\u{202E} all\u{0}\u{200B}\u{E0041}x") == "Home Ignore all x")
        #expect(ClaudeControl.shown(String(repeating: "é", count: 500)).unicodeScalars.count == 64)
        #expect(ClaudeControl.shown("Дом 🏠") == "Дом 🏠")
        #expect(ClaudeControl.shown("Home\u{202F}1\u{A0}\u{E0100}\u{E01EF}\u{FE0F}\u{34F}\u{3164}\u{2800}") == "Home 1")
    }

    @Test func saysOnOnlyWhenItIsConnected() async {
        let board = FakeBoard(["Home": .disconnected])
        board.result = .connecting
        let slow = await control(board).answer(.turnOn("Home"))
        #expect(!slow.isError && slow.text.contains("not connected yet") && slow.servers?.first?.state == .connecting)
        board.result = .disconnected
        #expect(await control(board).answer(.turnOn("Home")).isError)
    }

    @Test func tellsAFailureWithoutTheWordsOfMacOS() async {
        let board = FakeBoard(["Home": .connected])
        for error in [TunnelError.serverNotFound, TunnelError("secret.example.com"), NSError(domain: "secret.example.com", code: 1)] as [any Error] {
            board.failure = error
            for request in [ClaudeControl.Request.turnOn("Home"), .turnOff] {
                let answer = await control(board).answer(request)
                #expect(answer.isError && !answer.text.contains("secret") && answer.servers?.first?.state == .connected)
            }
        }
    }

    @Test func turnsOffAlsoWhenItIsOffAlready() async {
        let board = FakeBoard(["Home": .connected])
        for _ in 0..<2 {
            let answer = await control(board).answer(.turnOff)
            #expect(!answer.isError && answer.servers?.first?.state == .off)
        }
    }

    @Test func afterAnUpdateOnlyTurnsOff() async {
        let board = FakeBoard(["Home": .connected, "Office": .disconnected]), old = control(board, isUpToDate: false)
        #expect(await old.answer(.turnOn("Office")).isError && board.calls.isEmpty)
        #expect(await !old.answer(.status).isError)
        #expect(await !old.answer(.turnOff).isError && board.calls == ["off"])
    }

    @Test func waitsForItsTurn() async {
        let board = FakeBoard(["Home": .connected])
        #expect(await control(board, isFree: false).answer(.turnOff).isError && board.calls.isEmpty)
    }

    /// It has not begun, so it is neither promised nor done.
    @Test(.timeLimit(.minutes(1))) func doesNotBeginOnceClaudeIsGone() async {
        let board = FakeBoard(["Home": .connected])
        let (gate, open) = AsyncStream<Void>.makeStream()
        var isWaiting = false
        let control = ClaudeControl(board: board, mayUse: { true }, isUpToDate: { true }, lock: { [file] _ in
            isWaiting = true
            for await _ in gate { break }
            return SwitchLock(file)
        })
        let asking = Task { await control.answer(.turnOff) }
        while !isWaiting { await Task.yield() }
        await control.finish()
        open.yield()
        #expect(await asking.value.isError && board.calls.isEmpty)
    }

    @Test func givesTheLockTimeWithinTheLimit() async {
        var given: Duration?
        let board = FakeBoard(["Home": .connected])
        let control = ClaudeControl(board: board, limit: .seconds(45), mayUse: { true }, isUpToDate: { true }, lock: { given = $0; return nil })
        let answer = await control.answer(.turnOff)
        #expect(given == .seconds(15) && answer.isError && answer.text.contains("busy") && board.calls.isEmpty)
    }

    @Test func holdsTheLockUntilItIsDone() async throws {
        let program = FileManager.default.temporaryDirectory.appending(path: "vnp-lock-" + UUID().uuidString)
        try Data().write(to: program)
        defer { try? FileManager.default.removeItem(at: program) }
        let board = FakeBoard(["Home": .connected, "Office": .disconnected])
        var wasFree: Bool?
        board.halfway = { wasFree = SwitchLock(program) != nil }
        let control = ClaudeControl(board: board, patience: .zero, mayUse: { true }, isUpToDate: { true }, lock: { _ in SwitchLock(program) })
        #expect(await !control.answer(.turnOn("Office")).isError && wasFree == false)
        #expect(await SwitchLock.wait(for: program, within: .seconds(5)) != nil)
    }

    /// The time for an answer runs out, and Claude goes away, while no server is on.
    @Test(.timeLimit(.minutes(1))) func finishesWhatItHasBegun() async {
        let board = FakeBoard(["Home": .connected, "Office": .disconnected]), control = control(board, limit: .milliseconds(100))
        let (gate, open) = AsyncStream<Void>.makeStream()
        board.halfway = { for await _ in gate { break } }
        let first = await control.answer(.turnOn("Office"))
        #expect(!first.isError && first.text.contains("Still working") && first.servers?.contains { $0.state == .connected } == false)
        // Nothing new starts in between.
        #expect(await control.answer(.turnOff).isError && board.calls == ["on Office"])
        var isFinished = false
        let ending = Task { await control.finish(); isFinished = true }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!isFinished)
        open.yield()
        await ending.value
        #expect(board.list.last?.status == .connected)
        #expect(await control.answer(.turnOff).isError && board.calls == ["on Office"])
    }
}

@MainActor @Suite struct InboxTests {
    private func line(_ id: Any, _ method: String = "tools/list") -> LineReader.Line {
        .text(Data(#"{"jsonrpc":"2.0","id":\#(id),"method":"\#(method)"}"#.utf8))
    }
    private func takeBack(_ id: Any) -> LineReader.Line {
        .text(Data(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":\#(id)}}"#.utf8))
    }

    @Test func dropsWhatWasTakenBack() async {
        let inbox = Inbox()
        for line in [line(1), line(2), line("\"2\""), takeBack(2), takeBack(9)] { await inbox.put(line) }
        inbox.close()
        #expect(await inbox.next() == line(1) && !inbox.isCurrentTakenBack)
        await inbox.put(takeBack(1))
        #expect(inbox.isCurrentTakenBack)
        #expect(await inbox.next() == line("\"2\"") && !inbox.isCurrentTakenBack)
        #expect(await inbox.next() == nil)
    }

    @Test(.timeLimit(.minutes(1))) func holdsOnlyAFew() async {
        let inbox = Inbox(room: 2)
        var put = 0
        let reading = Task { for id in 1...5 { await inbox.put(line(id)); put = id }; inbox.close() }
        for _ in 0..<100 { await Task.yield() }
        #expect(put == 1)
        var got: [LineReader.Line] = []
        while let line = await inbox.next() { got.append(line) }
        await reading.value
        #expect(got == (1...5).map { line($0) } && put == 5)
    }
}

@MainActor @Suite struct MCPServerTests {
    private final class Log { var requests: [ClaudeControl.Request] = [] }
    private let log = Log()
    private let server: MCPServer
    private let meta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#

    init() {
        server = MCPServer(version: "1.1.0") { [log] in
            log.requests.append($0)
            return .init(text: "Done", servers: [.init(name: "Line\nbreak", state: .off)])
        }
    }

    private func ask(_ text: String) async throws -> [String: Any]? {
        guard let answer = await server.answer(.text(Data(text.utf8))) else { return nil }
        #expect(!answer.contains(0x0A))
        return try #require(JSONSerialization.jsonObject(with: answer) as? [String: Any])
    }
    private func result(_ text: String) async throws -> [String: Any] { try #require(try await ask(text)?["result"] as? [String: Any]) }
    private func code(_ text: String) async throws -> Int? { (try await ask(text)?["error"] as? [String: Any])?["code"] as? Int }

    @Test func speaksTheCurrentProtocol() async throws {
        let found = try await result(#"{"jsonrpc":"2.0","id":"d","method":"server/discover","params":{\#(meta)}}"#)
        #expect(found["supportedVersions"] as? [String] == ["2026-07-28"] && found["resultType"] as? String == "complete")
        #expect(found["ttlMs"] is Int && found["cacheScope"] as? String == "public")
        let tools = try await result(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{\#(meta)}}"#)
        #expect((tools["tools"] as? [[String: Any]])?.map { $0["name"] as? String } == ["status", "turn_on", "turn_off"] && tools["ttlMs"] is Int)
        let call = try await result(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{\#(meta),"name":"turn_on","arguments":{"server":"Home"}}}"#)
        #expect(call["resultType"] as? String == "complete" && call["isError"] as? Bool == false && log.requests == [.turnOn("Home")])
        let content = try #require(call["structuredContent"] as? [String: Any])
        #expect(content["message"] as? String == "Done" && (content["servers"] as? [[String: String]])?.first == ["name": "Line\nbreak", "state": "off"])
        #expect(try await code(#"{"jsonrpc":"2.0","id":3,"method":"ping","params":{\#(meta)}}"#) == -32601)
    }

    @Test func speaksTheFormerProtocol() async throws {
        // Not before it has introduced itself.
        #expect(try await code(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#) == -32602)
        for (asked, spoken) in [("2025-06-18", "2025-06-18"), ("2025-11-25", "2025-11-25"), ("2024-11-05", "2025-11-25"), ("2099-01-01", "2025-11-25")] {
            let hello = try await result(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"\#(asked)","capabilities":{}}}"#)
            #expect(hello["protocolVersion"] as? String == spoken && (hello["serverInfo"] as? [String: Any])?["version"] as? String == "1.1.0")
        }
        #expect(try await ask(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        #expect(try await result(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#).isEmpty)
        #expect(try await result(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)["resultType"] == nil)
        _ = try await result(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"turn_off","arguments":{}}}"#)
        #expect(log.requests == [.turnOff])
    }

    @Test func marksWhatEachToolDoes() async throws {
        let list = try await result(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{\#(meta)}}"#)
        let hints = try #require(list["tools"] as? [[String: Any]]).map { $0["annotations"] as? [String: Bool] ?? [:] }
        #expect(hints[0]["readOnlyHint"] == true && hints[1]["readOnlyHint"] == false && hints[1]["destructiveHint"] == false)
        #expect(hints[2]["readOnlyHint"] == false && hints[2]["destructiveHint"] == true)
    }

    @Test func refusesWhatDoesNotFit() async throws {
        func call(_ rest: String) -> String { #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{\#(meta),\#(rest)}}"# }
        #expect(try await code(call(#""name":"delete""#)) == -32602)
        #expect(try await code(call(#""name":5"#)) == -32602)
        #expect(try await code(call(#""name":"turn_off","arguments":[]"#)) == -32602)
        for odd in [#""name":"turn_off","arguments":{"server":"Home"}"#, #""name":"turn_on","arguments":{"server":5}"#,
                    #""name":"turn_on","arguments":{"server":"Home","path":"/"}"#, #""name":"turn_on","arguments":{"name":"Home"}"#] {
            #expect(try await result(call(odd))["isError"] as? Bool == true)
        }
        #expect(try await code("nonsense") == -32700)
        #expect(try await code("[]") == -32600)
        #expect(try await code(#"{"id":1,"method":"tools/list"}"#) == -32600)
        #expect(try await code(#"{"jsonrpc":"2.0","id":1}"#) == -32600)
        for id in ["null", "true", "1.5", "{}", "[1]"] { #expect(try await code(#"{"jsonrpc":"2.0","id":\#(id),"method":"ping"}"#) == -32600) }
        #expect(try await code(#"{"jsonrpc":"2.0","id":1,"method":"shutdown","params":{\#(meta)}}"#) == -32601)
        #expect(try await code(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}}"#) == -32602)
        #expect(await server.answer(.tooLong) != nil)
        #expect(await server.answer(.text(Data("{\"id\":1}".utf16.flatMap { [UInt8($0 & 255), UInt8($0 >> 8)] }))) != nil)
        // Nobody waits for an answer, so nothing is done either.
        #expect(try await ask(#"{"jsonrpc":"2.0","method":"tools/call","params":{\#(meta),"name":"turn_off"}}"#) == nil)
        #expect(try await ask(#"{"jsonrpc":"2.0","id":1,"result":{}}"#) == nil)
        #expect(log.requests.isEmpty)
    }

    @Test func namesTheVersionsItSpeaks() async throws {
        let answer = try await ask(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2030-01-01"}}}"#)
        let error = try #require(answer?["error"] as? [String: Any]), data = try #require(error["data"] as? [String: Any])
        #expect(error["code"] as? Int == -32022 && data["supported"] as? [String] == ["2026-07-28"] && data["requested"] as? String == "2030-01-01")
    }
}

@Suite struct HoverTests {
    @Test func pressingHidesTheTipUntilThePointerComesBack() {
        var hover = Hover<String>()
        // By the keyboard: the next tip still shows.
        hover.press("robot")
        hover.move("robot", inside: true)
        #expect(hover.tip == "robot")
        hover.press("robot")
        hover.move("robot", inside: true)
        #expect(hover.tip == nil && hover.item == "robot")
        // Leaving another icon late changes nothing.
        hover.move("plus", inside: false)
        #expect(hover.tip == nil && hover.item == "robot")
        hover.move("robot", inside: false)
        #expect(hover.item == nil)
        hover.move("robot", inside: true)
        #expect(hover.tip == "robot")
        hover.press("robot")
        hover.move("plus", inside: true)
        #expect(hover.tip == "plus")
    }
}
