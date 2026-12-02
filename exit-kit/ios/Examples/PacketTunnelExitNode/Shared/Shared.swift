import Foundation
import NotteExitKitCore

/// Values the app and the extension share. Replace the group identifier
/// with your own app group.
enum SharedContainer {
    static let appGroup = "group.com.example.notteexitkit"

    /// Tailscale's state (node key, prefs) lives in the app group so the
    /// extension keeps the same node across restarts.
    static var stateDirectory: URL {
        let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("NotteExitKit", isDirectory: true)
    }
}

/// The status the extension sends back to the app.
struct StatusMessage: Codable, Sendable {
    var stableNodeID: String?
    var backendState: String
    var online: Bool
    var exitRoutesApproved: Bool
    var forwarding: ForwardingStats

    init(_ s: ExitNodeStatus) {
        stableNodeID = s.stableNodeID
        backendState = s.backendState
        online = s.online
        exitRoutesApproved = s.exitRoutesApproved
        forwarding = s.forwarding
    }
}
