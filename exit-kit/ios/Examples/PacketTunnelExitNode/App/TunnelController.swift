import Foundation
import NetworkExtension

/// Installs and controls the packet tunnel configuration from the app.
@MainActor
final class TunnelController {
    static let extensionBundleID = "com.example.notteexitkit.tunnelapp.tunnel"

    /// Saves the VPN configuration (the first save shows the system's
    /// "Add VPN Configurations" prompt), then starts the tunnel with the
    /// auth key from your backend.
    ///
    /// On-demand keeps the tunnel connected: iOS restarts it after a
    /// reboot or when the network changes, without the app.
    func connect(authKey: String, hostname: String, controlURL: String) async throws {
        let manager = try await loadOrCreate()
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = Self.extensionBundleID
        proto.serverAddress = "Notte exit node"
        proto.providerConfiguration = ["hostname": hostname, "controlURL": controlURL]
        manager.protocolConfiguration = proto
        manager.localizedDescription = "Notte exit node"
        manager.isEnabled = true
        manager.onDemandRules = [NEOnDemandRuleConnect()]
        manager.isOnDemandEnabled = true
        try await manager.saveToPreferences()
        try await manager.loadFromPreferences()

        // The key is passed as a start option, not saved in the
        // configuration: the extension needs it only for the first login.
        try manager.connection.startVPNTunnel(options: ["authKey": authKey as NSString])
    }

    func disconnect() async throws {
        guard let manager = try await NETunnelProviderManager.loadAllFromPreferences().first else { return }
        manager.isOnDemandEnabled = false
        try await manager.saveToPreferences()
        manager.connection.stopVPNTunnel()
    }

    /// Asks the running extension for its status.
    func status() async throws -> StatusMessage? {
        guard let manager = try await NETunnelProviderManager.loadAllFromPreferences().first,
              let session = manager.connection as? NETunnelProviderSession,
              manager.connection.status == .connected else { return nil }
        let reply: Data? = try await withCheckedThrowingContinuation { cont in
            do {
                try session.sendProviderMessage(Data()) { cont.resume(returning: $0) }
            } catch {
                cont.resume(throwing: error)
            }
        }
        return try reply.map { try JSONDecoder().decode(StatusMessage.self, from: $0) }
    }

    private func loadOrCreate() async throws -> NETunnelProviderManager {
        try await NETunnelProviderManager.loadAllFromPreferences().first ?? NETunnelProviderManager()
    }
}
