import Foundation

/// Where a real app gets its Tailscale auth key.
///
/// Never ship an auth key in the app. Your backend asks Notte for a key for
/// the signed-in user and hands it to the app over your own authenticated
/// API. The app then sends the node's stable ID back, so Notte can route
/// that user's browser sessions through this device.
///
/// The endpoints below are placeholders for your own API.
struct AuthKeyProvider {
    var baseURL: URL
    var session: URLSession = .shared
    var userToken: String

    struct ExitNodeKey: Decodable {
        var authKey: String
        var hostname: String
    }

    /// POST /exit-node/key -> {"authKey": "...", "hostname": "..."}
    func fetchKey() async throws -> ExitNodeKey {
        var req = URLRequest(url: baseURL.appendingPathComponent("exit-node/key"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(userToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: req)
        try Self.check(response)
        return try JSONDecoder().decode(ExitNodeKey.self, from: data)
    }

    /// POST /exit-node/registration {"nodeID": "..."}
    func register(stableNodeID: String) async throws {
        var req = URLRequest(url: baseURL.appendingPathComponent("exit-node/registration"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(userToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["nodeID": stableNodeID])
        let (_, response) = try await session.data(for: req)
        try Self.check(response)
    }

    private static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
    }
}
