#if canImport(TailscaleKit)
import Foundation
import TailscaleKit
@_exported import NotteExitKitCore

/// Receives Tailscale's logs. TailscaleKit's protocol, re-exported so apps
/// only import NotteExitKit.
public typealias LogSink = TailscaleKit.LogSink

/// Runs a Tailscale exit node inside your app.
///
/// The node joins the tailnet with an auth key your backend gets from
/// Notte, advertises itself as an exit node, and forwards the TCP traffic
/// Notte browser sessions send through it to the internet, from this
/// device's connection.
///
/// ```swift
/// let exitNode = NotteExitNode()
/// let status = try await exitNode.start(authKey: key, hostname: "acme-ios-\(userID)")
/// try await backend.register(nodeID: status.stableNodeID)
/// ...
/// try await exitNode.stop()
/// ```
public actor NotteExitNode {
    public enum Error: Swift.Error, Equatable {
        case alreadyStarted
        case notStarted
        case tailscale(String)
    }

    /// Tailscale's hosted coordination server.
    public static let defaultControlURL = kDefaultControlURL

    private let stateDirectory: URL
    private let controlURL: String
    private let logger: LogSink?
    private var node: TailscaleNode?

    /// - Parameters:
    ///   - stateDirectory: Where Tailscale keeps the node key and state.
    ///     Defaults to Application Support/NotteExitKit. A Network
    ///     Extension should use its app group container.
    ///   - controlURL: The coordination server. Leave the default for
    ///     Tailscale's hosted service.
    ///   - logger: Receives Tailscale's logs. Nil discards them.
    public init(stateDirectory: URL? = nil,
                controlURL: String = NotteExitNode.defaultControlURL,
                logger: LogSink? = nil) {
        self.stateDirectory = stateDirectory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NotteExitKit", isDirectory: true)
        self.controlURL = controlURL
        self.logger = logger
    }

    /// Joins the tailnet, waits until the node is running, then turns on
    /// exit node mode.
    ///
    /// - Parameters:
    ///   - authKey: A Tailscale auth key from your backend. Pre-approved,
    ///     tagged keys work best; see the README.
    ///   - hostname: The node's name on the tailnet.
    ///   - ephemeral: Ephemeral nodes are removed from the tailnet shortly
    ///     after they go offline, so every start needs a new auth key and
    ///     joins as a new node with a new `stableNodeID`. A non-ephemeral
    ///     node keeps its identity in `stateDirectory`: later starts
    ///     reconnect as the same node, and it stays in the tailnet (offline)
    ///     while stopped. The in-app sample uses false.
    /// - Returns: The status after start. `stableNodeID` is set.
    @discardableResult
    public func start(authKey: String, hostname: String, ephemeral: Bool = true) async throws -> ExitNodeStatus {
        guard node == nil else { throw Error.alreadyStarted }

        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        let config = Configuration(hostName: hostname,
                                   path: stateDirectory.path,
                                   authKey: authKey,
                                   controlURL: controlURL,
                                   ephemeral: ephemeral)
        let node = try TailscaleNode(config: config, logger: logger)
        self.node = node
        do {
            try await node.up()
            try await Self.setExitNode(node, enabled: true)
        } catch {
            self.node = nil
            try? await node.close()
            throw error
        }
        return try await status()
    }

    /// Reads the current status and forwarding counters.
    public func status() async throws -> ExitNodeStatus {
        guard let node, let handle = await node.tailscale else { throw Error.notStarted }
        let statusJSON = try await node.statusJSON()

        var out: UnsafeMutablePointer<CChar>?
        let res = tailscale_exit_node_stats_json(handle, &out)
        guard res == 0, let out else { throw Error.tailscale(Self.lastError(handle, res)) }
        defer { free(out) }
        let statsJSON = Data(bytes: out, count: strlen(out))

        return try ExitNodeStatus(statusJSON: statusJSON, statsJSON: statsJSON)
    }

    /// Withdraws the exit routes and disconnects. An ephemeral node is then
    /// removed from the tailnet by Tailscale; a non-ephemeral node stays,
    /// offline, until the next start.
    public func stop() async throws {
        guard let node else { return }
        self.node = nil
        try? await Self.setExitNode(node, enabled: false)
        try await node.close()
    }

    private static func setExitNode(_ node: TailscaleNode, enabled: Bool) async throws {
        guard let handle = await node.tailscale else { throw Error.notStarted }
        // Blocks for up to 10 seconds while the routes change; keep it off
        // the actor's executor.
        let res = await Task.detached { tailscale_set_exit_node(handle, enabled ? 1 : 0) }.value
        guard res == 0 else { throw Error.tailscale(lastError(handle, res)) }
    }

    private static func lastError(_ handle: TailscaleHandle, _ code: Int32) -> String {
        var buf = [CChar](repeating: 0, count: 256)
        if tailscale_errmsg(handle, &buf, buf.count) == 0, buf[0] != 0 {
            return String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        return "libtailscale error \(code)"
    }
}
#endif
