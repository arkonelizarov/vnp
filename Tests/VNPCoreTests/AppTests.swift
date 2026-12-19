import Foundation
import NetworkExtension
import Testing
@testable import VNPCore

@Suite struct ServerTests {
    private func server(_ status: NEVPNStatus, auto: Bool = false, _ request: Server.Request? = nil) -> Server {
        Server(name: "Home", endpoint: "192.0.2.1:51820", status: status, isKeptOn: auto, request: request)
    }

    /// macOS tries again and again, so the status alone would make the switch jump back and forth.
    @Test func canAlwaysBeTurnedOffWhileItCannotConnect() {
        for status in [NEVPNStatus.disconnected, .connecting, .disconnecting, .reasserting, .connected, .invalid] {
            let server = server(status, auto: true)
            #expect(server.isOn && server.whenPressed == .init(name: "Home", isOn: false), "\(status.rawValue)")
        }
    }

    @Test func showsWhatWasAskedForAtOnce() {
        let on = server(.disconnected, .init(name: "Home", isOn: true))
        #expect(on.isOn && on.status == .connecting && !on.whenPressed.isOn)
        #expect(server(.connected, .init(name: "Home", isOn: true)).status == .connected)
        let off = server(.connected, auto: true, .init(name: "Home", isOn: false))
        #expect(!off.isOn && off.status == .disconnecting && off.whenPressed.isOn)
        #expect(server(.disconnected, auto: true, .init(name: "Home", isOn: false)).status == .disconnected)
    }

    @Test func showsOnlyOneServerAsOn() {
        let replaced = server(.connected, auto: true, .init(name: "Office", isOn: true))
        // It still carries the traffic, and a press on it brings it back.
        #expect(!replaced.isOn && replaced.status == .connected && replaced.whenPressed.isOn)
        #expect(server(.connected, auto: true, .init(name: "Office", isOn: false)).isOn)
    }

    @Test func isDeletedOnlyWhenItCarriesNothing() {
        #expect(server(.connected, auto: true).whyNotDeleted != nil && server(.disconnected, auto: true).whyNotDeleted != nil)
        // Being replaced, it looks off but still carries the traffic.
        #expect(server(.connected, auto: true, .init(name: "Office", isOn: true)).whyNotDeleted != nil)
        #expect(server(.connected, auto: true, .init(name: "Home", isOn: false)).whyNotDeleted == nil)
        #expect(server(.disconnected).whyNotDeleted == nil && server(.disconnecting).whyNotDeleted == nil)
    }

    @Test func noticesWhatWasDoneInSystemSettings() {
        #expect(server(.connected).isOn && server(.connecting).isOn)
        #expect(!server(.disconnected).isOn && !server(.disconnecting).isOn && server(.disconnected).whenPressed.isOn)
    }
}

@MainActor @Suite struct RequestTests {
    private final class Log { var lines: [String] = [] }
    private let log = Log(), on = Server.Request(name: "Home", isOn: true), off = Server.Request(name: "Home", isOn: false)

    @Test(.timeLimit(.minutes(1))) func lastPressWins() async {
        let requests = Requests {}
        requests.start(on, action: { [log] in
            log.lines.append("on")
            // Long enough to be stopped, short enough to end by itself if nobody does that.
            do { try await Task.sleep(for: .seconds(5)) } catch { log.lines.append("stopped"); throw error }
        }, isDone: { true }, failed: { [log] _ in log.lines.append("failed") })
        while log.lines.isEmpty { await Task.yield() }
        requests.start(off, action: { [log] in log.lines.append("off") }, isDone: { true }, failed: { [log] _ in log.lines.append("failed") })
        #expect(requests.current == off)
        await requests.finish()
        // The first ends before the second begins, and says nothing about having been stopped.
        #expect(log.lines == ["on", "stopped", "off"] && requests.current == nil)
    }

    @Test(.timeLimit(.minutes(1))) func lastsUntilMacOSShowsIt() async {
        var looks = 0
        var current: [Server.Request?] = []
        let requests = Requests(limit: .seconds(20)) {}
        requests.start(off, action: {}, isDone: { current.append(requests.current); looks += 1; return looks == 3 }, failed: { _ in })
        await requests.finish()
        #expect(looks == 3 && current == [off, off, off])
        // But not for ever.
        let hasty = Requests(limit: .milliseconds(50)) {}
        hasty.start(off, action: {}, isDone: { false }, failed: { _ in })
        await hasty.finish()
        #expect(hasty.current == nil)
    }

    @Test(.timeLimit(.minutes(1))) func tellsWhatFailedBeforeItEnds() async {
        var changes = 0
        let requests = Requests { changes += 1 }
        requests.start(on, action: { throw TunnelError.serverNotFound }, isDone: { true }, failed: { [log, on] error in
            #expect(requests.current == on)
            log.lines.append(error.localizedDescription)
        })
        await requests.finish()
        #expect(log.lines == [TunnelError.serverNotFound.localizedDescription] && changes == 2)
    }
}

@MainActor @Suite struct ExtensionStateTests {
    @Test func waitsUntilTheExtensionIsReady() async throws {
        var looks = 0
        try await ExtensionState.waitUntilReady { looks += 1; return looks < 4 ? .starting : .ready }
        #expect(looks >= 4)
    }

    @Test func saysWhyItIsNotReady() async {
        func reason(_ state: ExtensionState) async -> String? {
            do { try await ExtensionState.waitUntilReady(limit: .zero) { state } } catch { return error.localizedDescription }
            return nil
        }
        #expect(await reason(.ready) == nil)
        #expect(await reason(.needsApproval) == "Allow VNP in System Settings first.")
        #expect(await reason(.failed("Move VNP to the Applications folder.")) == "Move VNP to the Applications folder.")
        #expect(await reason(.starting) == "VNP is still starting. Try again in a minute.")
    }
}

@Suite struct CopyTests {
    /// A process that says when it is ready, so that nobody asks it to end too early.
    private func start(_ script: String) throws -> Copy {
        let process = Process(), output = Pipe()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", script + "; echo ready; while :; do /bin/sleep 0.1; done"]
        process.standardOutput = output
        try process.run()
        #expect(output.fileHandleForReading.readData(ofLength: 5) == Data("ready".utf8))
        return try #require(Copy(pid: process.processIdentifier))
    }

    private func end(_ copies: Copy...) { for copy in copies where copy.isRunning { kill(copy.pid, SIGKILL) } }

    @Test func keepsTheCopyStartedLast() {
        let first = Copy(pid: 900, started: 1), second = Copy(pid: 50, started: 2), third = Copy(pid: 60, started: 2)
        // macOS lists this copy too.
        #expect(first.toQuit(among: []) == [] && first.toQuit(among: [first]) == [])
        #expect(second.toQuit(among: [first, second]) == [first])
        #expect(first.toQuit(among: [first, second]) == nil)
        // Whatever they see of each other, in any order, exactly one stays.
        let all = [first, second, third]
        for copies in [all, all.reversed(), [second, third, first]] {
            #expect(copies.filter { $0.toQuit(among: copies) != nil } == [third])
        }
        #expect(third.toQuit(among: all) == [first, second])
    }

    @Test func readsWhenAProcessWasStarted() throws {
        let first = try start(":"), second = try start(":")
        defer { end(first, second) }
        #expect(second.toQuit(among: [first, second]) == [first])
        #expect(first.toQuit(among: [first, second]) == nil)
        // Another process may get the same number later, and some belong to others.
        #expect(first.isRunning && !Copy(pid: first.pid, started: first.started - 1).isRunning && Copy(pid: 1) == nil)
    }

    @Test func asksFirstAndForcesOnlyWhatStays() throws {
        let polite = try start(":"), stubborn = try start("trap '' TERM")
        defer { end(polite, stubborn) }
        var forced: [Copy] = []
        #expect(Copy.quit([polite, stubborn], patience: .seconds(3), ask: { kill($0.pid, SIGTERM) }, force: {
            forced.append($0)
            kill($0.pid, SIGKILL)
        }))
        #expect(forced == [stubborn] && !polite.isRunning && !stubborn.isRunning)
    }

    @Test func doesNotWaitForEver() throws {
        let copy = try start(":")
        defer { end(copy) }
        #expect(!Copy.quit([copy], patience: .milliseconds(200), ask: { _ in }, force: { _ in }))
    }
}

@Suite struct PlaceTests {
    /// A real disk image, opened where only this test sees it.
    @Test func knowsADiskThatCannotBeWritten() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "vnp-" + UUID().uuidString)
        let disk = folder.appending(path: "disk"), image = folder.appending(path: "VNP.dmg"), app = folder.appending(path: "source/VNP.test")
        defer { try? FileManager.default.removeItem(at: folder) }
        for new in [app, disk] { try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true) }
        // Without rights to the folder it is still a place to stay, like Applications for someone who is no administrator.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: app.path)
        #expect(!Place.isTemporary(app))
        try run("/usr/bin/hdiutil", "create", "-quiet", "-fs", "HFS+", "-srcfolder", app.deletingLastPathComponent().path, image.path)
        try run("/usr/bin/hdiutil", "attach", image.path, "-quiet", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", disk.path)
        defer { try? run("/usr/bin/hdiutil", "detach", disk.path, "-quiet", "-force") }
        #expect(Place.isTemporary(disk.appending(path: "VNP.test")))
        #expect(!Place.isTemporary(URL(filePath: "/nowhere/VNP.app")))
    }
}

@Suite struct ProblemTests {
    private func system(_ domain: String, _ code: Int) -> NSError {
        NSError(domain: domain, code: code, userInfo: [NSLocalizedDescriptionKey: "permission denied"])
    }

    @Test func keepsOwnWordsAndReplacesThoseOfMacOS() {
        #expect(Problem.text(for: TunnelError.serverNotFound, otherwise: "No") == TunnelError.serverNotFound.localizedDescription)
        #expect(Problem.text(for: ConfigError.tooLarge, otherwise: "No") == "The config is too large.")
        #expect(Problem.text(for: system(NSCocoaErrorDomain, 257), otherwise: "No") == "No")
    }

    @Test func saysWhatToDoWhenTheProfileWasRefused() {
        let refused = NEVPNError.Code.configurationReadWriteFailed.rawValue
        #expect(Problem.adding(system(NEVPNErrorDomain, refused)) == "Not added. Try again and click Allow when macOS asks.")
        #expect(Problem.adding(system(NEVPNErrorDomain, refused - 1)) == "macOS did not add the server. Try again.")
        #expect(Problem.adding(TunnelError("The extension is busy.")) == "The extension is busy.")
    }

    @Test func explainsWhyAConnectionEnded() {
        #expect(Problem.disconnect(TunnelError.serverNotFound) == TunnelError.serverNotFound.localizedDescription)
        #expect(Problem.disconnect(system(NEVPNConnectionErrorDomain, NEVPNConnectionError.noNetworkAvailable.rawValue)) == "No internet connection")
        #expect(Problem.disconnect(system(NEVPNConnectionErrorDomain, 1)) == "Could not connect")
    }
}
