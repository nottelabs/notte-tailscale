import NetworkExtension
import NotteExitKit
import os

/// Runs the exit node in a packet tunnel extension, so it keeps forwarding
/// while the app is in the background or not running.
///
/// The tunnel routes none of the device's own traffic: it exists only to
/// keep this process alive. Connections the exit node makes to the
/// internet come from the extension, and an extension's own sockets bypass
/// its tunnel, so they leave through the device's normal network (Wi-Fi or
/// cellular).
///
/// Limits to plan for (see the README): the system kills a packet tunnel
/// extension that goes over about 50 MB of memory; the user approves the
/// VPN configuration once; only one VPN configuration is active at a time.
final class PacketTunnelProvider: NEPacketTunnelProvider, @unchecked Sendable {
    private let log = Logger(subsystem: "com.example.notteexitkit.tunnel", category: "exit-node")
    private let holder = NodeHolder()

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping @Sendable (Error?) -> Void) {
        let config = (protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration ?? [:]
        guard let hostname = config["hostname"] as? String else {
            completionHandler(NEVPNError(.configurationInvalid))
            return
        }
        let controlURL = config["controlURL"] as? String ?? NotteExitNode.defaultControlURL

        // The auth key only comes with the first start, from the app. The
        // node is not ephemeral here, so its key stays in the shared
        // container and later starts (on-demand, after a reboot) log in
        // without one.
        let authKey = options?["authKey"] as? String ?? ""

        Task {
            do {
                let node = NotteExitNode(stateDirectory: SharedContainer.stateDirectory, controlURL: controlURL)
                let status = try await node.start(authKey: authKey, hostname: hostname, ephemeral: false)
                await holder.set(node)
                log.info("exit node running, node ID \(status.stableNodeID ?? "-", privacy: .public)")

                // A tunnel with no routes: the device's traffic is untouched.
                let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
                let ipv4 = NEIPv4Settings(addresses: ["192.0.2.1"], subnetMasks: ["255.255.255.255"])
                ipv4.includedRoutes = []
                settings.ipv4Settings = ipv4
                try await setTunnelNetworkSettings(settings)
                completionHandler(nil)
            } catch {
                log.error("start failed: \(String(describing: error), privacy: .public)")
                completionHandler(error)
            }
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping @Sendable () -> Void) {
        log.info("stopping, reason \(reason.rawValue, privacy: .public)")
        Task {
            try? await holder.take()?.stop()
            completionHandler()
        }
    }

    /// The app asks for the status with a message; the reply is JSON.
    override func handleAppMessage(_ messageData: Data, completionHandler: (@Sendable (Data?) -> Void)?) {
        Task {
            guard let node = await holder.node, let status = try? await node.status() else {
                completionHandler?(nil)
                return
            }
            completionHandler?(try? JSONEncoder().encode(StatusMessage(status)))
        }
    }
}

private actor NodeHolder {
    private(set) var node: NotteExitNode?
    func set(_ n: NotteExitNode) { node = n }
    func take() -> NotteExitNode? { defer { node = nil }; return node }
}
