import Foundation
import NotteExitKit
import Observation
import UIKit

/// Drives NotteExitNode for the sample UI.
@MainActor
@Observable
final class ExitNodeModel {
    enum Phase: Equatable {
        case stopped
        case starting
        case running
        case stopping
        case failed(String)
    }

    // Settings. A real app gets the auth key from its own backend, which
    // gets it from Notte (see AuthKeyProvider.swift); the fields are here
    // to try the sample by hand. Launch arguments prefill them, for example
    // -controlURL http://127.0.0.1:8977 -authKey ... -autostart YES
    var controlURL: String
    var authKey: String
    var hostname: String

    private(set) var phase: Phase = .stopped
    private(set) var status = ExitNodeStatus()
    private(set) var logTail: [String] = []

    private let logFile: FileLog
    private var exitNode: NotteExitNode?
    private var poller: Task<Void, Never>?
    private var resumeOnForeground = false

    init() {
        let defaults = UserDefaults.standard
        controlURL = defaults.string(forKey: "controlURL") ?? "https://controlplane.tailscale.com"
        authKey = defaults.string(forKey: "authKey") ?? ""
        hostname = defaults.string(forKey: "hostname") ?? "notte-exit-\(UIDevice.current.name.lowercased().filter { $0.isLetter || $0.isNumber })"
        logFile = FileLog(name: "tailscale.log")
        if defaults.bool(forKey: "autostart") {
            Task { await start() }
        }
    }

    func start() async {
        guard phase == .stopped || phase.isFailure else { return }
        guard !authKey.isEmpty else {
            phase = .failed("Enter an auth key.")
            return
        }
        phase = .starting
        logFile.truncate()
        let node = NotteExitNode(controlURL: controlURL, logger: logFile)
        exitNode = node
        startPolling()
        do {
            // Not ephemeral: the node keeps its identity across trips to
            // the background, so it comes back with the same stable node
            // ID and no new auth key, and the ID your backend stored for
            // this user stays valid.
            status = try await node.start(authKey: authKey, hostname: hostname, ephemeral: false)
            phase = .running
        } catch {
            exitNode = nil
            phase = .failed(String(describing: error))
            try? await node.stop()
        }
    }

    func stop() async {
        guard let node = exitNode else { return }
        phase = .stopping
        exitNode = nil
        try? await node.stop()
        poller?.cancel()
        poller = nil
        status = ExitNodeStatus()
        phase = .stopped
    }

    func pauseForBackground() {
        guard exitNode != nil else { return }
        resumeOnForeground = true
        // Ask for a little background time so the node can withdraw its
        // routes and go offline before iOS suspends the app.
        let app = UIApplication.shared
        let taskID = app.beginBackgroundTask(withName: "Stop exit node")
        Task {
            await stop()
            app.endBackgroundTask(taskID)
        }
    }

    func resumeFromBackground() {
        guard resumeOnForeground else { return }
        resumeOnForeground = false
        Task { await start() }
    }

    private func startPolling() {
        poller?.cancel()
        poller = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func refresh() async {
        logTail = logFile.tail(lines: 8)
        guard let node = exitNode, phase == .running else { return }
        if let s = try? await node.status() {
            status = s
        }
    }
}

extension ExitNodeModel.Phase {
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}
