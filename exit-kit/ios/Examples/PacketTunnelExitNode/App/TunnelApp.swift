import SwiftUI

@main
struct TunnelApp: App {
    var body: some Scene {
        WindowGroup { TunnelView() }
    }
}

struct TunnelView: View {
    @State private var authKey = ""
    @State private var hostname = "notte-exit-ios"
    @State private var controlURL = "https://controlplane.tailscale.com"
    @State private var status: StatusMessage?
    @State private var error: String?
    private let controller = TunnelController()

    var body: some View {
        NavigationStack {
            Form {
                Section("Tailnet") {
                    TextField("Control URL", text: $controlURL)
                    TextField("Hostname", text: $hostname)
                    SecureField("Auth key from your backend", text: $authKey)
                }
                Section {
                    Button("Connect (always on)") {
                        Task {
                            do { try await controller.connect(authKey: authKey, hostname: hostname, controlURL: controlURL) }
                            catch { self.error = String(describing: error) }
                        }
                    }
                    Button("Disconnect", role: .destructive) {
                        Task { try? await controller.disconnect() }
                    }
                    Button("Refresh status") {
                        Task { status = try? await controller.status() }
                    }
                    if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                }
                if let status {
                    Section("Exit node") {
                        LabeledContent("State", value: status.backendState)
                        LabeledContent("Node ID", value: status.stableNodeID ?? "-")
                        LabeledContent("Routes approved", value: status.exitRoutesApproved ? "yes" : "no")
                        LabeledContent("Connections", value: "\(status.forwarding.accepted)")
                    }
                }
            }
            .navigationTitle("Exit node (tunnel)")
        }
    }
}
