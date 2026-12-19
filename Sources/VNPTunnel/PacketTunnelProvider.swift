import NetworkExtension
import os
import VNPCore

/// Started by macOS for each connection. macOS owns the interface, routes and DNS, and removes
/// them when the tunnel ends for any reason. Safe to share between threads: what changes is used
/// on `queue` only.
final class PacketTunnelProvider: NEPacketTunnelProvider, @unchecked Sendable {
    private let log = Logger(subsystem: "VNP", category: "tunnel")
    private lazy var adapter = WireGuardAdapter(with: self) { [log] level, message in
        // Messages may name the server, so they stay private in the system log.
        if level == .error { log.error("\(message, privacy: .private)") } else { log.debug("\(message, privacy: .private)") }
    }

    private let queue = DispatchQueue(label: "VNP.start")
    private var isStopped = false

    override func startTunnel(options: [String: NSObject]?, completionHandler reply: @escaping (Error?) -> Void) {
        adapter.claimInterface()
        // A failed start gives its interface back at once: macOS may reuse it for the next try.
        let completionHandler: (Error?) -> Void = { [adapter] error in
            if error == nil { reply(nil) } else { adapter.stop { _ in reply(error) } }
        }
        do {
            guard let id = (protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration?["id"] as? String else {
                throw TunnelError("The VPN profile has no config.")
            }
            let store = try ConfigStore.standard(), config = try store.load(id: id)
            guard config.routesAllTraffic, !config.hosts.isEmpty else { return start(config, completionHandler) }
            // macOS may block lookups right now, so the last known address will do. It is never
            // used for other servers: nothing blocks their lookup, and the server may have moved.
            let isKnown = try store.remember([:], id: id)
            ServerLookup.find(config.hosts, within: isKnown ? 2 : 10) { [self] found in
                queue.async { [self] in
                    guard !isStopped else { return completionHandler(TunnelError("Stopped.")) }
                    do {
                        guard try store.remember(found, id: id) else { throw TunnelError.serverNotFound }
                        start(config.reaching(try store.addresses(id: id)), completionHandler)
                    } catch {
                        log.error("\(error.localizedDescription, privacy: .public)")
                        completionHandler(error)
                    }
                }
            }
        } catch {
            log.error("Invalid config: \(error.localizedDescription, privacy: .public)")
            completionHandler(error)
        }
    }

    private func start(_ config: TunnelConfig, _ completionHandler: @escaping (Error?) -> Void) {
        let configuration: TunnelConfiguration
        do { configuration = try TunnelConfiguration(fromWgQuickConfig: config.renderedForWireGuardKit) } catch {
            log.error("Invalid config: \(error.localizedDescription, privacy: .public)")
            return completionHandler(error)
        }
        adapter.start(tunnelConfiguration: configuration) { [log] error in
            guard let error else { return completionHandler(nil) }
            if case .setNetworkSettings(let reason) = error { log.error("\(reason.localizedDescription, privacy: .private)") }
            let text = switch error {
            case .dnsResolution: TunnelError.serverNotFound.localizedDescription
            case .setNetworkSettings: "macOS rejected the config's network settings."
            case .startWireGuardBackend(let code): "WireGuard did not start (\(code))."
            case .cannotLocateTunnelFileDescriptor, .invalidState: "Could not open the tunnel."
            }
            log.error("\(text, privacy: .public)")
            completionHandler(TunnelError(text))
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        queue.async { [self] in
            isStopped = true
            adapter.stop { _ in completionHandler() }
        }
    }

    /// The app asks for live counters and the last handshake.
    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        adapter.getRuntimeConfiguration { completionHandler?($0.map(TunnelStatistics.init(runtime:)).flatMap { try? JSONEncoder().encode($0) }) }
    }
}
