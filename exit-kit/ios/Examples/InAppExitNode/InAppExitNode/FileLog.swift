import Foundation
import NotteExitKit

/// Sends Tailscale's logs to a file in Caches, so the sample can show the
/// last lines. Ship your own LogSink, or none, in a real app: Tailscale's
/// logs include tailnet addresses and peer names.
final class FileLog: LogSink, @unchecked Sendable {
    let url: URL
    private let handle: FileHandle

    init(name: String) {
        url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try! FileHandle(forWritingTo: url)
        handle.seekToEndOfFile()
    }

    var logFileHandle: Int32? { handle.fileDescriptor }

    func log(_ message: String) {
        handle.write(Data((message + "\n").utf8))
    }

    func truncate() {
        try? handle.truncate(atOffset: 0)
    }

    func tail(lines: Int) -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").suffix(lines).map(String.init)
    }
}
