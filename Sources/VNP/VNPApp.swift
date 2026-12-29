import Accessibility
import Combine
import NetworkExtension
import SwiftUI
import VNPCore

/// The menu bar icon and the window under it. SwiftUI's own `MenuBarExtra` cannot be opened by the app itself.
@main
@MainActor
final class VNPApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private static let shared = VNPApp()
    private let model = AppModel()
    private let motion = LogoMotion()
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private lazy var panel = PanelWindow(model: model)
    private var watching: Set<AnyCancellable> = []
    private var lastClosed = ContinuousClock.now - .seconds(1)
    private var hasLaunched = false
    private var announcements = Announcements()

    static func main() {
        // First of all: what follows ends other copies and connects.
        if MCPRequest.isIn(CommandLine.arguments) { MCPMode.run() }
        // Before the model exists: it installs the extension and may connect.
        OneCopy.keep([Bundle.main.bundleIdentifier ?? ""])
        NSApplication.shared.delegate = shared
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.mainMenu = .shortcuts(app: "VNP", target: shared, close: #selector(hide))
        NSApplication.shared.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let isQuiet = startedQuietly
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.sendAction(on: .leftMouseDown)
        motion.$position.sink { [item] in item.button?.image = Logo.menuBarImage($0) }.store(in: &watching)
        model.$servers.sink { [weak self] in self?.updateIcon($0) }.store(in: &watching)
        // It tells before the change; a moment later all of it can be read.
        model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.announce() }.store(in: &watching)
        panel.delegate = self
        panel.onClose = { [weak self] in self?.hide() }
        model.isWindowInUse = { [panel] in !panel.mayRestart }
        // Before that, what there is to see is seen when the window opens anyway.
        model.showWindow = { [weak self] isSoon in
            guard let self, hasLaunched, isSoon || NSApp.isActive || panel.isVisible else { return }
            show()
        }
        // The menu bar places the icon a moment after launch, and the window hangs under it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.hasLaunched = true
            if !isQuiet { self?.show() }
        }
    }

    /// Opened again from Finder or Spotlight.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        show()
        return false
    }

    /// Config files opened with VNP from Finder. The window opens once they are dealt with.
    func application(_ application: NSApplication, open urls: [URL]) {
        model.importFiles(urls.filter(\.isFileURL), isAsking: true)
    }

    /// Started by macOS at login or by an update, not by a person: no window then.
    private var startedQuietly: Bool {
        if CommandLine.arguments.contains(Updater.quietly) { return true }
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    private func updateIcon(_ servers: [Server]) {
        let (position, state) = switch servers.first(where: \.isOn)?.status {
        case .connected: (Logo.on, "connected")
        case .connecting, .reasserting: (Logo.connecting, "connecting")
        default: (Logo.off, "disconnected")
        }
        motion.move(to: position)
        item.button?.setAccessibilityLabel("VNP: \(state)")
    }

    /// What others see change, VoiceOver says.
    private func announce() {
        if let news = announcements.next(state: model.hasRead ? model.title : nil, message: model.message) {
            AccessibilityNotification.Announcement(news).post()
        }
    }

    // MARK: - Window

    @objc private func toggle() {
        if panel.isVisible { return hide() }
        // The click on the icon may already have closed the window by taking the keyboard from it.
        if .now - lastClosed > .milliseconds(200) { show() }
    }

    private func show() {
        guard !panel.isVisible else { return panel.makeKeyAndOrderFront(nil) }
        model.isPanelOpen = true
        panel.open(under: item.isVisible ? item.button?.window?.frame : nil)
        // The button drops its highlight when the mouse goes up, which ends its own event loop.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { if let self, self.panel.isVisible { self.item.button?.highlight(true) } }
        }
    }

    @objc private func hide() {
        guard panel.isVisible else { return }
        lastClosed = .now
        panel.orderOut(nil)
        item.button?.highlight(false)
        model.isPanelOpen = false
    }

    /// A click elsewhere closes the window.
    func windowDidResignKey(_ notification: Notification) { hide() }
}

private extension NSMenu {
    /// Never seen, but macOS takes the usual shortcuts, such as Command-Q and Command-V, from the main menu.
    static func shortcuts(app: String, target: AnyObject, close: Selector) -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [(String, Selector, String)]) -> NSMenu {
            let menu = NSMenu(title: title)
            for (name, action, key) in items { menu.addItem(withTitle: name, action: action, keyEquivalent: key) }
            main.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
            return menu
        }
        let own = add(app, [("Close", close, "w"), ("Quit \(app)", #selector(NSApplication.terminate), "q")])
        own.items[0].target = target
        _ = add("Edit", [("Undo", Selector(("undo:")), "z"), ("Redo", Selector(("redo:")), "Z"), ("Cut", #selector(NSText.cut), "x"),
                         ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste), "v"),
                         ("Select All", #selector(NSText.selectAll), "a")])
        return main
    }
}
