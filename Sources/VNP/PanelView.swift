import SwiftUI
import VNPCore

enum FooterItem { case add, claude, launch, update, quit }

struct PanelView: View {
    @ObservedObject var model: AppModel
    /// The footer icon under the pointer.
    @State var hover = Hover<FooterItem>()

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
            if model.offersClaudeHelp { claudeHelp }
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
            if let problem = model.problem {
                // A longer text takes two smaller lines, which fit in the space around the header.
                ViewThatFits(in: .horizontal) {
                    NoticeLine(text: problem).font(.callout.weight(.semibold))
                    NoticeLine(text: problem, lines: 2).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            } else if !model.servers.isEmpty, model.extensionState == .needsApproval {
                approval
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text(model.title).font(.headline)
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

    private var approval: some View {
        HStack(spacing: 6) {
            Text(AppModel.approval).font(.callout).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button("Open") { model.openExtensionSettings() }
                .controlSize(.small)
                .accessibilityHint("Opens Login Items & Extensions. VNP is under Network Extensions.")
        }
        .frame(height: 18)
    }

    /// What is left to do after turning Claude access on. The window grows for it, and nothing above it moves.
    private var claudeHelp: some View {
        HStack(spacing: 8) {
            Text("Now connect Claude.").font(.callout)
            Spacer(minLength: 0)
            Button("Show How") { model.openClaudeHelp() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityHint("Opens the instructions on superdone.co")
        }
        .padding(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 6))
        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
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

    /// "1.0.2 (12)", the way Apple writes it.
    private var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? ""
        guard let build = AppInfo.build(info["CFBundleVersion"] as? String ?? "") else { return short }
        return AppInfo.label(version: short, build: build)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Menu {
                Button("From .conf File…") { model.importFiles() }
                Button("From Clipboard") { model.importClipboard() }
            } label: {
                Label("Add a server", systemImage: "plus").labelStyle(.iconOnly)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            // Easier to hit than it looks, without taking more room.
            .padding(EdgeInsets(top: -6.25, leading: -4, bottom: -6.25, trailing: -3))
            .onHover { hover.move(.add, inside: $0) }
            Spacer()
                .overlay(alignment: hover.item == .add ? .leading : .trailing) { tip }
            FooterButton(icon: model.claudeAccess ? .claudeOn : .claudeOff, isOn: model.claudeAccess, isHovered: hover.item == .claude) {
                hover.press(.claude)
                model.claudeAccess.toggle()
            }
                .accessibilityLabel("Claude access")
                .accessibilityValue(model.claudeAccess ? "On" : "Off")
                .accessibilityHint("Lets Claude turn the VPN on and off. \(Self.whatClaudeGets)")
                .onHover { hover.move(.claude, inside: $0) }
            FooterButton(icon: model.autoLaunch ? .launchOn : .launchOff, isOn: model.autoLaunch, isHovered: hover.item == .launch) { model.autoLaunch.toggle() }
                .accessibilityLabel("Auto-launch")
                .accessibilityValue(model.autoLaunch ? "On" : "Off")
                .onHover { hover.move(.launch, inside: $0) }
            FooterButton(icon: model.autoUpdate ? .updateOn : .updateOff, isOn: model.autoUpdate, isHovered: hover.item == .update) { model.autoUpdate.toggle() }
                .accessibilityLabel("Auto-update")
                .accessibilityValue(model.autoUpdate ? "On" : "Off")
                .accessibilityHint([model.updateNote, "Version \(version)"].compactMap { $0 }.joined(separator: ". "))
                .onHover { hover.move(.update, inside: $0) }
            FooterButton(icon: .quit, isHovered: hover.item == .quit) { NSApp.terminate(nil) }
                .keyboardShortcut("q")
                .onHover { hover.move(.quit, inside: $0) }
                .accessibilityLabel("Quit VNP")
        }
        .font(.system(size: 13, weight: .medium))
        // The window closes without telling where the pointer went.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in hover = Hover() }
    }

    /// Shown at once, unlike the system tooltip, which waits. It uses the free space next to the icons, so it covers nothing.
    @ViewBuilder private var tip: some View {
        if let tipText {
            // A long one takes more lines, so that it does not cover the plus. The longest does, for as long as it is read.
            let isLong = tipText.count > 20, isLongest = tipText.count > 40
            // The build number stays with its version.
            Text(tipText.replacingOccurrences(of: " (", with: "\u{A0}("))
                .font(.caption)
                .fixedSize(horizontal: !isLong, vertical: true)
                .frame(width: isLongest ? 130 : isLong ? 110 : nil, alignment: .leading)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.12)))
                .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
                // Three lines are higher than the row of icons, and there is more room above it than below.
                .offset(y: isLongest ? -6 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private static let whatClaudeGets = "Server names and status go to its AI service."

    private var tipText: String? {
        switch hover.tip {
        case .add: "Add a server"
        case .claude: model.claudeAccess ? "Claude access on" : "Turn on Claude access. \(Self.whatClaudeGets)"
        case .launch: "Auto-launch \(model.autoLaunch ? "on" : "off")"
        case .update where model.autoUpdate && model.updateNote != nil: model.updateNote
        case .update: "Auto-update \(model.autoUpdate ? "on" : "off"), \(version)"
        case .quit: "Quit"
        case nil: nil
        }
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

/// One server in the list. Its switch, or a click on the row, turns it on or off. A right-click, the Delete key or
/// the cross, which shows when the row is pointed at or chosen with the keyboard, deletes it.
private struct ServerRow: View {
    @ObservedObject var model: AppModel
    let server: Server
    @State private var isHovered = false
    @State private var isCrossHovered = false
    @FocusState private var isSwitchChosen: Bool
    @FocusState private var isCrossChosen: Bool
    private var showsCross: Bool { isHovered || isSwitchChosen || isCrossChosen }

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
                // A long text ends before the cross instead of moving.
                .mask {
                    HStack(spacing: 0) {
                        Rectangle()
                        if showsCross {
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 12)
                            Color.clear.frame(width: 22)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // The switch does the same; one of them is enough for the keyboard and VoiceOver.
            .focusable(false)
            .accessibilityHidden(true)
            .overlay(alignment: .trailing) { cross }
            Toggle(server.name, isOn: Binding(get: { server.isOn }, set: { _ in model.press(server) }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(.green)
                .labelsHidden()
                .focused($isSwitchChosen)
                .accessibilityHint(notice ?? server.endpoint)
                .accessibilityAction(named: "Delete") { model.remove(server) }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(server.isOn ? Color.green.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in
            // Not while the key is still being handled, and not in a task: all others would wait for the answer.
            RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated { model.remove(server) } }
            return .handled
        }
        .contextMenu { Button("Delete…", role: .destructive) { model.remove(server) } }
        // The window closes without telling where the pointer went.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in isHovered = false }
    }

    private var cross: some View {
        Button { model.remove(server) } label: {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.primary.opacity(isCrossHovered ? 1 : 0.6))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($isCrossChosen)
        .onHover { isCrossHovered = $0 }
        .accessibilityLabel("Delete \(server.name)")
        .opacity(showsCross ? 1 : 0)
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
