import VNPCore

/// Something the user should know, shown where it happened: in the server's row, or in the header.
struct Notice: Equatable {
    var server: String?
    let text: String
}

/// What the header says.
extension AppModel {
    static let approval = "Allow VNP in System Settings."

    var title: String {
        if adding > 0 { return "Adding…" }
        return switch current?.status {
        case .connecting: "Connecting…"
        case .reasserting: "Reconnecting…"
        case .disconnecting: "Disconnecting…"
        case .connected: statistics.map { $0.lastHandshake == nil } == true ? "Waiting for server" : "Connected"
        default: "Disconnected"
        }
    }

    /// Needs attention and is not about one server.
    var problem: String? {
        if let notice, notice.server == nil { return notice.text }
        if case .failed(let reason) = extensionState { return reason }
        return nil
    }

    /// The message to say aloud, also one in a server's row.
    var message: String? {
        if let notice, let server = notice.server { return "\(server): \(notice.text)" }
        return problem ?? (extensionState == .needsApproval ? Self.approval : nil)
    }
}
