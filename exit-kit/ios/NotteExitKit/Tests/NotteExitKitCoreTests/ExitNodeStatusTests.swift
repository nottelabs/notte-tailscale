import Foundation
import Testing
@testable import NotteExitKitCore

// The fixtures are real ipnstate.Status documents from a tsnet node on
// Tailscale's test coordination server, before and after its exit routes
// were approved.

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

@Test func parsesNodeBeforeApproval() throws {
    let status = try ExitNodeStatus(statusJSON: fixture("status-running-not-advertised"), statsJSON: nil)
    #expect(status.backendState == "Running")
    #expect(status.isRunning)
    #expect(status.online)
    #expect(status.stableNodeID == "TESTCTRL00000001")
    #expect(status.hostName == "phone")
    #expect(status.tailscaleIPs.first == "100.64.0.1")
    #expect(!status.exitRoutesApproved)
    #expect(status.forwarding == ForwardingStats())
}

@Test func detectsApprovedExitRoutes() throws {
    let stats = Data(#"{"enabled":true,"active":2,"accepted":5,"refused":1,"failed":0,"bytesIn":4096,"bytesOut":13312}"#.utf8)
    let status = try ExitNodeStatus(statusJSON: fixture("status-running-approved"), statsJSON: stats)
    #expect(status.exitRoutesApproved)
    #expect(status.forwarding.enabled)
    #expect(status.forwarding.active == 2)
    #expect(status.forwarding.accepted == 5)
    #expect(status.forwarding.refused == 1)
    #expect(status.forwarding.bytesIn == 4096)
    #expect(status.forwarding.bytesOut == 13312)
}

@Test func onlyIPv4RouteIsNotApproved() throws {
    let json = Data(#"{"BackendState":"Running","Self":{"ID":"n1","Online":true,"AllowedIPs":["100.64.0.1/32","0.0.0.0/0"]}}"#.utf8)
    let status = try ExitNodeStatus(statusJSON: json, statsJSON: nil)
    #expect(!status.exitRoutesApproved)
}

@Test func nodeBeforeLoginHasNoID() throws {
    let json = Data(#"{"BackendState":"NeedsLogin","Self":{"ID":"","Online":false}}"#.utf8)
    let status = try ExitNodeStatus(statusJSON: json, statsJSON: nil)
    #expect(status.stableNodeID == nil)
    #expect(!status.isRunning)
    #expect(!status.online)
}
