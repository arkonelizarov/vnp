// A stand-in for AppModel with example servers, so the real panel can be drawn for the README.
import AppKit
@preconcurrency import NetworkExtension
import VNPCore

@MainActor final class AppModel: ObservableObject {
    static var count = 1
    static var connected = true
    @Published var servers = Array([
        Server(name: "Home", endpoint: "vpn.example.com:51820", status: connected ? .connected : .disconnected, isKeptOn: connected),
        Server(name: "Office", endpoint: "office.example.com:51820", status: .disconnected, isKeptOn: false),
    ].prefix(count))
    @Published var statistics: TunnelStatistics? = !connected ? nil : TunnelStatistics(runtime: "rx_bytes=48200000\ntx_bytes=6100000\nlast_handshake_time_sec=1700000000")
    @Published var notice: Notice?
    var isPanelOpen = false
    @Published var claudeAccess = false
    @Published var offersClaudeHelp = false
    func openClaudeHelp() {}
    @Published var autoLaunch = true
    @Published var autoUpdate = true
    var adding = 0
    @Published var updateNote: String?
    var extensionState = ExtensionState.ready
    var selected: Server? { servers.first }
    var current: Server? { servers.first }
    func openExtensionSettings() {}
    func press(_ server: Server) {}
    func importFiles() {}
    func importClipboard() {}
    func remove(_ server: Server) {}
}
