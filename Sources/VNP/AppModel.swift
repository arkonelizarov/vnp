import AppKit
@preconcurrency import NetworkExtension
import ServiceManagement
import UniformTypeIdentifiers
import VNPCore

extension SMAppService: @retroactive LoginService {
    public var isOn: Bool { status == .enabled }
    public var isBlocked: Bool { status == .requiresApproval }
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var servers: [Server] = []
    @Published private(set) var statistics: TunnelStatistics?
    @Published private(set) var notice: Notice?
    /// Traffic is only read while someone can see it.
    var isPanelOpen = false {
        didSet {
            guard isPanelOpen != oldValue else { return }
            // A server's notice stays until the next try; anything else has been read by now.
            if !isPanelOpen, notice?.server == nil { notice = nil }
            updateStatisticsLoop()
            // It may have been changed in System Settings.
            if isPanelOpen, opensAtLogin != loginItem.isOn { opensAtLogin = loginItem.isOn }
        }
    }
    @Published var selectedName: String? {
        didSet { UserDefaults.standard.set(selectedName, forKey: "selected") }
    }
    /// Install new versions by itself. Turning it on checks at once.
    @Published var autoUpdate: Bool {
        didSet {
            UserDefaults.standard.set(autoUpdate, forKey: "autoUpdate")
            if autoUpdate, !oldValue { Task { await updater.check() } }
        }
    }
    /// What the updater is doing right now, if anything.
    @Published private(set) var updateNote: String?
    /// Open VNP at login.
    var autoLaunch: Bool {
        get { opensAtLogin }
        set {
            if notice?.server == nil { notice = nil }
            do {
                if try !loginItem.set(newValue) { notice = Self.autoLaunchBlocked }
            } catch { notice = Self.autoLaunchFailed(error) }
            opensAtLogin = loginItem.isOn
        }
    }
    private static let autoLaunchBlocked = Notice(text: "To open VNP at login, allow it in System Settings → General → Login Items.")
    private static func autoLaunchFailed(_ error: Error) -> Notice {
        Notice(text: Problem.text(for: error, otherwise: "Could not change Auto-launch. Try again."))
    }
    @Published private var opensAtLogin = false
    private let loginItem = LoginItem(service: SMAppService.mainApp)

    private var tunnels: [SystemTunnel] = []
    private var lastStatus: [String: NEVPNStatus] = [:]
    /// What the user asked for last. It replaces anything still under way.
    private var pending: (request: Server.Request, task: Task<Void, Never>)?
    private var statisticsLoop: Task<Void, Never>?
    private let extensionID = (Bundle.main.bundleIdentifier ?? "") + ".network"
    private let client: ConfigClient
    private let installer = ExtensionInstaller()
    private let updater: Updater
    @Published private(set) var extensionState = ExtensionState.starting

    var selected: Server? { servers.first { $0.name == selectedName } ?? servers.first }
    /// The one the header is about.
    var current: Server? { servers.first(where: \.isOn) ?? servers.first { $0.status == .disconnecting } ?? selected }
    var isBusy: Bool { servers.contains { [.connecting, .disconnecting, .reasserting].contains($0.status) } }

    /// Connecting, adding a server, or someone at the window or a dialog: no moment to restart for an update.
    private var isInUse: Bool { isBusy || pending != nil || adding > 0 || isWindowInUse() }
    /// Until the window is known, it counts as in use.
    var isWindowInUse: () -> Bool = { true }
    /// Every question and every file dialog closes the window, so it is opened again to show what came of it.
    var showWindow: () -> Void = {}
    private var adding = 0

    init() {
        selectedName = UserDefaults.standard.string(forKey: "selected")
        autoUpdate = UserDefaults.standard.object(forKey: "autoUpdate") as? Bool ?? true
        func info(_ key: String) -> String { Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "" }
        client = ConfigClient(service: info("VNPService"), extensionID: extensionID, team: info("VNPTeam"))
        updater = Updater(repository: info("VNPUpdateRepository"), team: info("VNPTeam"))
        do { if try !loginItem.start() { notice = Self.autoLaunchBlocked } } catch { notice = Self.autoLaunchFailed(error) }
        opensAtLogin = loginItem.isOn
        installer.onChange = { [weak self] state in
            guard let self else { return }
            self.extensionState = state
            if state == .ready { Task { await self.start() } }
        }
        installer.activate(extensionID)
        updater.onNote = { [weak self] in self?.updateNote = $0 }
        updater.start(isEnabled: { [weak self] in self?.autoUpdate ?? false }, mayRestart: { [weak self] in self?.isInUse == false })
        Task { [weak self] in
            await self?.reload()
            for await _ in NotificationCenter.default.notifications(named: .NEVPNStatusDidChange).map({ _ in () }) {
                guard let self else { return }
                await self.statusChanged()
            }
        }
        Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .NEVPNConfigurationChange).map({ _ in () }) {
                guard let self else { return }
                await self.reload()
            }
        }
    }

    private func updateStatisticsLoop() {
        statisticsLoop?.cancel()
        statisticsLoop = nil
        guard let tunnel = tunnels.first(where: { $0.status == .connected }) else { return statistics = nil }
        guard isPanelOpen else { return }
        statisticsLoop = Task { [weak self] in
            while !Task.isCancelled {
                let new = await tunnel.statistics()
                guard let self, !Task.isCancelled else { return }
                if self.statistics != new { self.statistics = new }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func start() async {
        await reload()
        for tunnel in tunnels {
            do {
                try await tunnel.migrate(extensionID: extensionID, client: client)
                await protect(tunnel)
            } catch { notice = Notice(server: tunnel.name, text: Problem.text(for: error, otherwise: "Delete it and add it again")) }
        }
        publish()
        // macOS keeps the tunnel up by itself, but not always after an update: for a moment it does not
        // know the new extension yet, refuses to connect and does not try again. Its status may also
        // be out of date then, so a server that seems to be on is looked at again.
        let isStillOff = await Retry.run { serverToTurnOn != nil } action: {
            if let name = serverToTurnOn { connect(name) }
        }
        if isStillOff, let name = serverToTurnOn { notice = Notice(server: name, text: Self.shouldBeOn) }
    }

    /// A server that should be on, while none is and nobody is changing that.
    private var serverToTurnOn: String? {
        guard pending == nil, tunnels.allSatisfy({ [.disconnected, .invalid].contains($0.status) }) else { return nil }
        return tunnels.first(where: \.isAutoConnect)?.name
    }

    private func reload() async {
        do { tunnels = try await SystemTunnel.loadAll() } catch { notice = Notice(text: Self.unread(error)) }
        // A server that was already on when VNP opened has not just connected.
        for tunnel in tunnels where lastStatus[tunnel.name] == nil { lastStatus[tunnel.name] = tunnel.status }
        publish()
        updateStatisticsLoop()
    }

    private func publish() {
        let new = tunnels
            .map { Server(name: $0.name, endpoint: $0.endpoint, status: $0.status, isAutoConnect: $0.isAutoConnect, request: pending?.request) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if servers != new { servers = new }
    }

    private func statusChanged() async {
        publish()
        updateStatisticsLoop()
        for tunnel in tunnels {
            let old = lastStatus.updateValue(tunnel.status, forKey: tunnel.name)
            // Coming back from a short drop is still the same connection.
            if tunnel.status == .connected, old != .connected, old != .reasserting {
                if notice?.server == tunnel.name, notice?.text != Self.withoutScripts { notice = nil }
                // If it fails, the old key stays known and goes at the next connection.
                try? await tunnel.finishMigration()
                // Its address may have been out of reach when VNP opened.
                await protect(tunnel)
            }
            // macOS goes on trying by itself. What matters then is that the server should be on.
            if tunnel.status == .disconnected, old == .connecting, tunnel.isAutoConnect, notice != Notice(server: tunnel.name, text: Self.shouldBeOn),
               let reason = await tunnel.lastError() {
                notice = Notice(server: tunnel.name, text: reason)
            }
        }
    }

    /// Says so when a server that is on does not have its protection.
    private func protect(_ tunnel: SystemTunnel) async {
        let result = await tunnel.protect(client: client)
        let isOn = tunnel.status == .connected || tunnel.status == .reasserting
        switch result {
        case .later where isOn: notice = Notice(server: tunnel.name, text: "Turn off and on to protect all traffic")
        case .failed where isOn: notice = Notice(server: tunnel.name, text: Self.unchecked)
        case .asItShouldBe where notice == Notice(server: tunnel.name, text: Self.unchecked): notice = nil
        default: break
        }
    }

    private static func unread(_ error: Error) -> String {
        Problem.text(for: error, otherwise: "Could not read the servers. Quit VNP and open it again.")
    }
    private static let shouldBeOn = "Should be on, but could not connect"
    private static let unchecked = "Could not check its protection"

    // MARK: - Connection

    /// Always possible, whatever the server or another one is doing: the last press wins.
    func press(_ server: Server) {
        if server.whenPressed.isOn { return connect(server.name) }
        notice = nil
        run(server.whenPressed, orSay: "Could not turn it off. Try again.") { try await $0.disconnect() }
    }

    private func connect(_ name: String) {
        selectedName = name
        // Not at launch, when nobody has seen the notice yet.
        if isPanelOpen { notice = nil }
        run(Server.Request(name: name, isOn: true), orSay: "Could not turn it on. Try again.") { [tunnels, client] tunnel in
            try await tunnel.connect(insteadOf: tunnels.filter { $0.name != name }, client: client)
        }
    }

    private func run(_ request: Server.Request, orSay failure: String, _ action: @escaping @MainActor (SystemTunnel) async throws -> Void) {
        guard let tunnel = tunnels.first(where: { $0.name == request.name }) else { return }
        let previous = pending?.task
        previous?.cancel()
        pending = (request, Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            do { try await action(tunnel) } catch {
                // Cancelled by a newer request, which says by itself how it went.
                guard !Task.isCancelled else { return }
                notice = Notice(server: request.name, text: Problem.text(for: error, otherwise: failure))
                // What could not be saved must not look as if it had been.
                await reload()
            }
            if !Task.isCancelled { pending = nil }
            publish()
        })
        publish()
    }

    func openExtensionSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Configs

    func importFiles() {
        let panel = NSOpenPanel()
        panel.title = "Import WireGuard Config"
        panel.prompt = "Import"
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType(filenameExtension: "conf") ?? .data, .plainText]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return showWindow() }
        importFiles(panel.urls)
    }

    /// `isAsking` is for files that were opened with VNP and not chosen in it: a double click on a download
    /// must not add a server, let alone turn it on, without a word.
    func importFiles(_ urls: [URL], isAsking: Bool = false) {
        notice = nil
        adding += 1
        Task {
            defer {
                adding -= 1
                showWindow()
            }
            for url in urls {
                let name = url.deletingPathExtension().lastPathComponent
                do {
                    let text = try TunnelConfig.text(of: url)
                    if isAsking {
                        let config = try TunnelConfig(parsing: text)
                        // Right after launch the list may not be known yet, and the question depends on it.
                        tunnels = try await SystemTunnel.loadAll()
                        guard await confirm(config, name: name) else { return }
                    }
                    try await add(text, name: name)
                } catch {
                    notice = Notice(text: "\(url.lastPathComponent): \(Problem.text(for: error, otherwise: "Could not read the file."))")
                }
            }
        }
    }

    func importClipboard() {
        notice = nil
        let copied = NSPasteboard.general.changeCount
        guard let text = NSPasteboard.general.string(forType: .string) else {
            notice = Notice(text: "The clipboard has no text.")
            return
        }
        do { _ = try TunnelConfig(parsing: text) } catch { return notice = Notice(text: error.localizedDescription) }
        guard let name = askName() else { return showWindow() }
        adding += 1
        Task {
            defer {
                adding -= 1
                showWindow()
            }
            do {
                try await add(text, name: name)
                // The config holds a private key: do not leave it on the clipboard. Something copied since then stays.
                if NSPasteboard.general.changeCount == copied { NSPasteboard.general.clearContents() }
            } catch { notice = Notice(text: error.localizedDescription) }
        }
    }

    /// The name and the addresses come from the file, so they are shown cut to a sensible length.
    private func confirm(_ config: TunnelConfig, name: String) async -> Bool {
        let servers = config.endpoints
        let alert = NSAlert()
        alert.messageText = "Add “\(name.components(separatedBy: .newlines).joined(separator: " ").prefix(60))”?"
        alert.informativeText = "Server: " + servers.prefix(3).map(TunnelConfig.short).joined(separator: ", ") + (servers.count > 3 ? " and \(servers.count - 3) more" : "")
            + "\n\nThe owner of a VPN server can see where you connect. Add only a config you trust."
            + (tunnels.isEmpty ? " It turns on right away." : "")
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        // Not right here: while a dialog runs inside a task, all others wait, also the news that the extension is ready.
        // In this mode a second question waits for the answer to the first.
        return await withCheckedContinuation { continuation in
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated {
                    NSApp.activate(ignoringOtherApps: true)
                    continuation.resume(returning: alert.runModal() == .alertFirstButtonReturn)
                }
            }
        }
    }

    private static let withoutScripts = "Added without its scripts"
    private static let notFound = "Added but off: server not found"

    private func askName() -> String? {
        let field = NSTextField(string: "WireGuard")
        field.frame = NSRect(x: 0, y: 0, width: 230, height: 24)
        let alert = NSAlert()
        alert.messageText = "Name this connection"
        alert.informativeText = "The clipboard holds your private key, so it will be cleared after adding."
        alert.accessoryView = field
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    private func add(_ text: String, name: String) async throws {
        let config = try TunnelConfig(parsing: text)
        try await ExtensionState.waitUntilReady { extensionState }
        do { tunnels = try await SystemTunnel.loadAll() } catch { throw TunnelError(Self.unread(error)) }
        let base = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "WireGuard" : name
        var unique = base
        var counter = 2
        while tunnels.contains(where: { $0.name == unique }) {
            unique = "\(base) \(counter)"
            counter += 1
        }
        // The first server auto-connects; later ones are up to the user.
        let isAsAsked: Bool
        do {
            isAsAsked = try await SystemTunnel.add(config, name: unique, autoConnect: tunnels.isEmpty, extensionID: extensionID, client: client)
        } catch { throw TunnelError(Problem.adding(error)) }
        await reload()
        selectedName = unique
        if !isAsAsked {
            notice = Notice(server: unique, text: Self.notFound)
        } else if config.hadScripts {
            notice = Notice(server: unique, text: Self.withoutScripts)
        }
    }

    func remove(_ server: Server) {
        guard !server.isOn else {
            notice = Notice(server: server.name, text: "Turn it off before deleting")
            return
        }
        let alert = NSAlert()
        alert.messageText = "Delete “\(server.name)”?"
        alert.informativeText = "The config and its private key will be deleted from this Mac. This cannot be undone."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return showWindow() }
        let connecting = pending?.request.name == server.name ? pending?.task : nil
        if let connecting {
            connecting.cancel()
            pending = nil
        }
        Task {
            await connecting?.value
            do { try await tunnels.first { $0.name == server.name }?.remove(client: client) }
            catch { notice = Notice(server: server.name, text: Problem.text(for: error, otherwise: "Could not delete it. Try again.")) }
            await reload()
            showWindow()
        }
    }
}
