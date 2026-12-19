import SwiftUI
import VNPCore

enum FooterItem { case add, launch, update, quit }

struct PanelView: View {
    @ObservedObject var model: AppModel
    /// The footer icon under the pointer.
    @State var hovered: FooterItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if model.servers.isEmpty, model.extensionState == .needsApproval {
                approval
            } else if model.servers.isEmpty {
                Text("Click + to add your .conf file.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(height: 18)
            } else {
                servers
            }
            footer
        }
        .padding(14)
        .frame(width: 290)
        // Opaque, so the desktop does not show through (also in screenshots).
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
    }

    /// One line that never changes height: status on the left, traffic on the right. Something that
    /// needs attention and is not about one server takes the status's place.
    private var header: some View {
        Group {
            if let problem {
                // A longer text takes two smaller lines, which fit in the space around the header.
                ViewThatFits(in: .horizontal) {
                    NoticeLine(text: problem).font(.callout.weight(.semibold))
                    NoticeLine(text: problem, lines: 2).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            } else if !model.servers.isEmpty, model.extensionState == .needsApproval {
                approval
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.headline)
                    Spacer(minLength: 8)
                    Text(traffic ?? " ")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .accessibilityHidden(traffic == nil)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 19)
    }

    private var problem: String? {
        if let notice = model.notice, notice.server == nil { return notice.text }
        if case .failed(let reason) = model.extensionState { return reason }
        return nil
    }

    private var approval: some View {
        HStack(spacing: 6) {
            Text("Allow VNP in System Settings.").font(.callout).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button("Open") { model.openExtensionSettings() }
                .controlSize(.small)
                .accessibilityHint("Opens Login Items & Extensions. VNP is under Network Extensions.")
        }
        .frame(height: 18)
    }

    private var title: String {
        if model.adding > 0 { return "Adding…" }
        return switch model.current?.status {
        case .connecting: "Connecting…"
        case .reasserting: "Reconnecting…"
        case .disconnecting: "Disconnecting…"
        case .connected: model.statistics.map { $0.lastHandshake == nil } == true ? "Waiting for server" : "Connected"
        default: "Disconnected"
        }
    }

    /// Traffic while connected. The server's name is already in the list, or there is only one.
    private var traffic: String? {
        guard let statistics = model.statistics, model.current?.status == .connected else { return nil }
        return "↓\u{2009}\(format(statistics.received))   ↑\u{2009}\(format(statistics.sent))"
    }

    @ViewBuilder private var servers: some View {
        if model.servers.count > 6 { ScrollView { rows }.frame(height: 220) } else { rows }
    }

    private var rows: some View {
        VStack(spacing: 2) {
            ForEach(model.servers) { server in
                ServerRow(model: model, server: server)
            }
        }
        .padding(.horizontal, -8)
    }

    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    private var footer: some View {
        HStack(spacing: 16) {
            Menu {
                Button("From .conf File…") { model.importFiles() }
                Button("From Clipboard") { model.importClipboard() }
            } label: {
                Label("Add a server", systemImage: "plus").labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .onHover { hover(.add, $0) }
            Spacer()
                .overlay(alignment: hovered == .add ? .leading : .trailing) { tip }
            FooterButton(icon: model.autoLaunch ? .launchOn : .launchOff, isOn: model.autoLaunch, isHovered: hovered == .launch) { model.autoLaunch.toggle() }
                .accessibilityLabel("Auto-launch")
                .accessibilityValue(model.autoLaunch ? "On" : "Off")
                .onHover { hover(.launch, $0) }
            FooterButton(icon: model.autoUpdate ? .updateOn : .updateOff, isOn: model.autoUpdate, isHovered: hovered == .update) { model.autoUpdate.toggle() }
                .accessibilityLabel("Auto-update")
                .accessibilityValue(model.autoUpdate ? "On" : "Off")
                .accessibilityHint([model.updateNote, "Version \(version)"].compactMap { $0 }.joined(separator: ". "))
                .onHover { hover(.update, $0) }
            FooterButton(icon: .quit, isHovered: hovered == .quit) { NSApp.terminate(nil) }
                .keyboardShortcut("q")
                .onHover { hover(.quit, $0) }
                .accessibilityLabel("Quit VNP")
        }
        .font(.system(size: 13, weight: .medium))
        // The window closes without telling where the pointer went.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in hovered = nil }
    }

    /// Shown at once, unlike the system tooltip, which waits. It uses the free space next to the icons, so it covers nothing.
    @ViewBuilder private var tip: some View {
        if let tipText {
            // A long one takes two lines, so that it does not cover the plus.
            let isLong = tipText.count > 26
            Text(tipText)
                .font(.caption)
                .fixedSize(horizontal: !isLong, vertical: true)
                .frame(width: isLong ? 128 : nil, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.12)))
                .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var tipText: String? {
        switch hovered {
        case .add: "Add a server"
        case .launch: "Auto-launch \(model.autoLaunch ? "on" : "off")"
        case .update where model.autoUpdate && model.updateNote != nil: model.updateNote
        case .update: "Auto-update \(model.autoUpdate ? "on" : "off"), \(version)"
        case .quit: "Quit"
        case nil: nil
        }
    }

    private func hover(_ icon: FooterItem, _ inside: Bool) {
        if inside { hovered = icon } else if hovered == icon { hovered = nil }
    }
}

/// Short sizes for the subtitle: "48 MB", "6.1 MB", "820 KB".
private func format(_ bytes: UInt64) -> String {
    let value = Double(bytes)
    let units = ["B", "KB", "MB", "GB", "TB"]
    var size = value, unit = 0
    while size >= 1000, unit < units.count - 1 { size /= 1000; unit += 1 }
    let number = size < 10 && unit > 0 ? String(format: "%.1f", size) : String(Int(size.rounded()))
    return "\(number) \(units[unit])"
}

/// An icon at the bottom of the window. Easier to hit than it looks, without taking more room.
private struct FooterButton: View {
    let icon: FooterIcon
    var isOn = false
    let isHovered: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            icon.image
                .frame(width: 18, height: 15.5)
                .contentShape(Rectangle().size(width: 28, height: 28).offset(x: -5, y: -6.25))
        }
        .buttonStyle(.plain)
        .foregroundStyle(isOn ? Color.accentColor : .primary.opacity(isHovered ? 1 : 0.68))
    }
}

/// One server in the list. Its switch, or a click on the row, turns it on or off; right-click deletes it.
private struct ServerRow: View {
    @ObservedObject var model: AppModel
    let server: Server

    var body: some View {
        HStack(spacing: 8) {
            Button { model.press(server) } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(server.name).lineLimit(1)
                    Group {
                        if let notice {
                            NoticeLine(text: notice)
                        } else {
                            Text(server.endpoint).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .font(.caption)
                    .frame(height: 15)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // The switch does the same; one of them is enough for the keyboard and VoiceOver.
            .focusable(false)
            .accessibilityHidden(true)
            Toggle(server.name, isOn: Binding(get: { server.isOn }, set: { _ in model.press(server) }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(.green)
                .labelsHidden()
                .accessibilityHint(notice ?? server.endpoint)
                .accessibilityAction(named: "Delete") { model.remove(server) }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(server.isOn ? Color.green.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contextMenu { Button("Delete…", role: .destructive) { model.remove(server) } }
    }

    private var notice: String? { model.notice?.server == server.name ? model.notice?.text : nil }
}

/// A text with a warning sign. The pointer shows the whole text when it does not fit.
private struct NoticeLine: View {
    let text: String
    var lines = 1

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
            Text(text).lineLimit(lines).truncationMode(.tail)
        }
        .help(text)
    }
}
