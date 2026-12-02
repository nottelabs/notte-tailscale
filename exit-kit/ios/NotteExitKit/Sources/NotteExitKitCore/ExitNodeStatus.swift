import Foundation

/// A snapshot of the exit node, built from Tailscale's status and the
/// forwarding counters.
public struct ExitNodeStatus: Sendable, Equatable {
    /// Tailscale's stable node ID (for example "nXXXXXXCNTRL"). Send it to
    /// your backend so Notte can route a browser session through this
    /// device. Nil until the node has logged in.
    public var stableNodeID: String?

    /// "NoState", "NeedsLogin", "Starting", "Running", "Stopped", ...
    public var backendState: String

    /// True while the node holds a live connection to the Tailscale
    /// coordination server.
    public var online: Bool

    /// The node's tailnet addresses.
    public var tailscaleIPs: [String]

    /// The node's name on the tailnet.
    public var hostName: String?

    /// True once the tailnet approved 0.0.0.0/0 and ::/0 for this node,
    /// in the admin console or through an autoApprovers rule. Peers can
    /// only use the exit node after that.
    public var exitRoutesApproved: Bool

    /// Forwarding counters since the node started.
    public var forwarding: ForwardingStats

    public var isRunning: Bool { backendState == "Running" }

    public init(
        stableNodeID: String? = nil,
        backendState: String = "NoState",
        online: Bool = false,
        tailscaleIPs: [String] = [],
        hostName: String? = nil,
        exitRoutesApproved: Bool = false,
        forwarding: ForwardingStats = ForwardingStats()
    ) {
        self.stableNodeID = stableNodeID
        self.backendState = backendState
        self.online = online
        self.tailscaleIPs = tailscaleIPs
        self.hostName = hostName
        self.exitRoutesApproved = exitRoutesApproved
        self.forwarding = forwarding
    }

    /// Builds a status from the JSON documents libtailscale returns:
    /// `tailscale_status_json` (ipnstate.Status) and
    /// `tailscale_exit_node_stats_json`.
    public init(statusJSON: Data, statsJSON: Data?) throws {
        let raw = try JSONDecoder().decode(RawStatus.self, from: statusJSON)
        let allowed = Set(raw.Self?.AllowedIPs ?? [])
        self.init(
            stableNodeID: raw.Self?.ID.flatMap { $0.isEmpty ? nil : $0 },
            backendState: raw.BackendState ?? "NoState",
            online: raw.Self?.Online ?? false,
            tailscaleIPs: raw.Self?.TailscaleIPs ?? raw.TailscaleIPs ?? [],
            hostName: raw.Self?.HostName,
            exitRoutesApproved: allowed.contains("0.0.0.0/0") && allowed.contains("::/0"),
            forwarding: try statsJSON.map { try JSONDecoder().decode(ForwardingStats.self, from: $0) }
                ?? ForwardingStats()
        )
    }
}

/// Counters for the connections the exit node forwarded.
public struct ForwardingStats: Sendable, Equatable, Codable {
    /// True while the exit node forwards traffic and advertises its routes.
    public var enabled: Bool = false
    /// Connections open now.
    public var active: Int64 = 0
    /// Connections accepted for forwarding.
    public var accepted: Int64 = 0
    /// Connections refused because the destination was private, loopback
    /// or on the tailnet.
    public var refused: Int64 = 0
    /// Connections whose destination could not be reached.
    public var failed: Int64 = 0
    /// Bytes from tailnet peers to destinations.
    public var bytesIn: Int64 = 0
    /// Bytes from destinations back to tailnet peers.
    public var bytesOut: Int64 = 0

    public init() {}
}

// The subset of ipnstate.Status that NotteExitKit reads.
private struct RawStatus: Decodable {
    var BackendState: String?
    var TailscaleIPs: [String]?
    var `Self`: RawPeer?

    struct RawPeer: Decodable {
        var ID: String?
        var HostName: String?
        var Online: Bool?
        var TailscaleIPs: [String]?
        var AllowedIPs: [String]?
    }
}
