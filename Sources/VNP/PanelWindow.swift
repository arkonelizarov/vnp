import AppKit
import SwiftUI
import VNPCore

/// The window under the menu bar icon. It takes the keyboard without making VNP the app in front.
final class PanelWindow: NSPanel {
    var onClose: () -> Void = {}
    private var lastUsed = ProcessInfo.processInfo.systemUptime
    private var sizing: NSKeyValueObservation?
    private var icon: NSRect?

    init(model: AppModel) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        let shape = RoundedRectangle(cornerRadius: 12)
        let controller = NSHostingController(rootView: PanelView(model: model).clipShape(shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)))
        controller.sizingOptions = .preferredContentSize
        contentViewController = controller
        // Never seen, but VoiceOver says it.
        title = "VNP"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        // Panels hide by default when another app comes to the front.
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        sizing = controller.observe(\.preferredContentSize) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.fit() }
        }
    }

    /// Nobody is using the window or answering a question, so a restart disturbs nobody.
    var mayRestart: Bool {
        Idle.mayRestart(isWindowOpen: isVisible, untouched: ProcessInfo.processInfo.systemUptime - lastUsed, isAsking: NSApp.modalWindow != nil)
    }

    func open(under icon: NSRect?) {
        lastUsed = ProcessInfo.processInfo.systemUptime
        self.icon = icon
        fit()
        makeKeyAndOrderFront(nil)
    }

    /// Servers come and go. The window grows downwards: its top stays where it is.
    private func fit() {
        guard let size = contentViewController?.view.fittingSize, size.width > 0 else { return }
        let screens = NSScreen.screens.map { WindowPlace.Screen(frame: $0.frame, visible: $0.visibleFrame) }
        setFrame(WindowPlace.frame(for: size, under: icon, on: screens), display: true)
        invalidateShadow()
    }

    override var canBecomeKey: Bool { true }

    /// Escape.
    override func cancelOperation(_ sender: Any?) { onClose() }

    override func sendEvent(_ event: NSEvent) {
        if [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel, .mouseMoved].contains(event.type) {
            lastUsed = ProcessInfo.processInfo.systemUptime
        }
        super.sendEvent(event)
    }
}
