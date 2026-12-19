import Foundation
import NetworkExtension
import Testing
@testable import VNPCore

@Suite struct ServerTests {
    private func server(_ status: NEVPNStatus, auto: Bool = false, _ request: Server.Request? = nil) -> Server {
        Server(name: "Home", endpoint: "192.0.2.1:51820", status: status, isAutoConnect: auto, request: request)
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

    @Test func noticesWhatWasDoneInSystemSettings() {
        #expect(server(.connected).isOn && server(.connecting).isOn)
        #expect(!server(.disconnected).isOn && !server(.disconnecting).isOn && server(.disconnected).whenPressed.isOn)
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

@Suite struct OnlyCopyTests {
    @Test func endsOnlyCopiesOpenedBefore() {
        let start: [pid_t: Double] = [10: 100, 20: 200, 30: 300, 31: 300]
        func outdated(_ own: pid_t) -> [pid_t] { OnlyCopy.outdated([10, 20, 30, 31, 99], own: own) { start[$0].map(Date.init(timeIntervalSince1970:)) } }
        #expect(outdated(20) == [10])
        // Opened at the same moment: exactly one of the two stays.
        #expect(outdated(30) == [10, 20] && outdated(31) == [10, 20, 30])
        #expect(outdated(10).isEmpty && outdated(99).isEmpty)
    }

    @Test func knowsWhenAProcessStarted() async throws {
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        child.arguments = ["60"]
        try child.run()
        defer { child.terminate() }
        let own = ProcessInfo.processInfo.processIdentifier
        #expect(OnlyCopy.outdated([own, child.processIdentifier], own: child.processIdentifier) == [own])
        #expect(OnlyCopy.outdated([own, child.processIdentifier], own: own).isEmpty)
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
