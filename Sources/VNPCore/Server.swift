import NetworkExtension

/// One server as the window shows it.
public struct Server: Identifiable, Equatable, Sendable {
    /// What the user asked for last, while it is still being done.
    public struct Request: Equatable, Sendable {
        public let name: String
        public let isOn: Bool
        public init(name: String, isOn: Bool) {
            self.name = name
            self.isOn = isOn
        }
    }

    public let name: String
    public let endpoint: String
    /// Looking the server up comes before macOS knows about the connection. The user sees that as connecting too.
    public let status: NEVPNStatus
    /// What its switch shows: what the user wants, not how far the connection is. A server that cannot connect
    /// goes back and forth between connecting and disconnected, and must be possible to turn off at any time.
    public let isOn: Bool
    public var id: String { name }

    /// `isKeptOn` says whether macOS connects it by itself, again and again.
    public init(name: String, endpoint: String, status: NEVPNStatus, isKeptOn: Bool, request: Request? = nil) {
        self.name = name
        self.endpoint = endpoint
        // Someone may also have turned it on in System Settings.
        let isActive = [.connected, .connecting, .reasserting].contains(status)
        switch request {
        case let request? where request.name == name:
            isOn = request.isOn
            self.status = request.isOn ? (isActive ? status : .connecting) : (isActive ? .disconnecting : status)
        case let request?:
            // Only one server is on at a time, so turning one on turns the others off.
            isOn = !request.isOn && (isKeptOn || isActive)
            self.status = status
        case nil:
            isOn = isKeptOn || isActive
            self.status = status
        }
    }

    /// Why it cannot be deleted now, if so. One that is being replaced by another server still carries the traffic.
    public var whyNotDeleted: String? {
        if isOn { return "Turn it off before deleting" }
        return [.connected, .connecting, .reasserting].contains(status) ? "Still connected. Try again in a moment." : nil
    }

    /// What a press on its switch or its row asks for.
    public var whenPressed: Request { Request(name: name, isOn: !isOn) }
}
