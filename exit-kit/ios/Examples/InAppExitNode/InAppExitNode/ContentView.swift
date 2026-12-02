import NotteExitKit
import SwiftUI

struct ContentView: View {
    @Bindable var model: ExitNodeModel

    var body: some View {
        NavigationStack {
            Form {
                Section("Tailnet") {
                    LabeledContent("Control") {
                        TextField("Control URL", text: $model.controlURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Hostname") {
                        TextField("Hostname", text: $model.hostname)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Auth key") {
                        SecureField("From your backend", text: $model.authKey)
                            .multilineTextAlignment(.trailing)
                    }
                }
                .disabled(model.phase != .stopped && !model.phase.isFailure)

                Section {
                    switch model.phase {
                    case .stopped, .failed:
                        Button("Start exit node") { Task { await model.start() } }
                    case .starting:
                        HStack { ProgressView(); Text("Joining the tailnet...") }
                    case .running:
                        Button("Stop exit node", role: .destructive) { Task { await model.stop() } }
                    case .stopping:
                        HStack { ProgressView(); Text("Leaving the tailnet...") }
                    }
                    if case .failed(let message) = model.phase {
                        Text(message).foregroundStyle(.red).font(.footnote)
                    }
                }

                Section("Node") {
                    row("State", model.status.backendState)
                    row("Online", model.status.online ? "yes" : "no")
                    row("Node ID", model.status.stableNodeID ?? "-")
                    row("Tailnet IPs", model.status.tailscaleIPs.joined(separator: "\n"))
                    row("Exit routes", model.status.forwarding.enabled
                        ? (model.status.exitRoutesApproved ? "advertised, approved" : "advertised, waiting for approval")
                        : "not advertised")
                }

                Section("Forwarded traffic") {
                    let f = model.status.forwarding
                    row("Connections", "\(f.accepted) total, \(f.active) open")
                    row("Refused / failed", "\(f.refused) / \(f.failed)")
                    row("Sent", bytes(f.bytesIn))
                    row("Received", bytes(f.bytesOut))
                }

                if !model.logTail.isEmpty {
                    Section("Tailscale log") {
                        Text(model.logTail.joined(separator: "\n"))
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Exit node")
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        LabeledContent(label) {
            Text(value).monospaced().font(.footnote).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }

    private func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .binary)
    }
}
