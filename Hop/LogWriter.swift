import Foundation

/// Appends golink's output and Hop's own events to the server log,
/// rotating it to `golink.log.1` once it passes `maxBytes`.
final class LogWriter: @unchecked Sendable {
    private let url: URL
    private let maxBytes: UInt64
    private let queue = DispatchQueue(label: "Hop.LogWriter")
    private var handle: FileHandle?
    private var lastServerLine: String?

    init(url: URL, maxBytes: UInt64 = 5 * 1024 * 1024) {
        self.url = url
        self.maxBytes = maxBytes
    }

    /// Writes raw output from golink.
    func writeServerOutput(_ data: Data) {
        queue.async {
            if let text = String(data: data, encoding: .utf8),
               let line = text.split(whereSeparator: \.isNewline).last(where: { !$0.allSatisfy(\.isWhitespace) }) {
                self.lastServerLine = String(line)
            }
            self.append(data)
        }
    }

    /// Writes a timestamped line describing something Hop did.
    func note(_ message: String) {
        let stamp = Self.timestamp.string(from: Date())
        let data = Data("\(stamp) [hop] \(message)\n".utf8)
        queue.async { self.append(data) }
    }

    /// The most recent non-empty line golink printed, if any.
    func lastLine() -> String? {
        queue.sync { lastServerLine }
    }

    func resetLastLine() {
        queue.sync { lastServerLine = nil }
    }

    func close() {
        queue.sync {
            try? handle?.close()
            handle = nil
        }
    }

    // MARK: - Private (call on `queue`)

    private func append(_ data: Data) {
        rotateIfNeeded()
        guard let handle = openHandle() else { return }
        handle.seekToEndOfFile()
        handle.write(data)
    }

    private func openHandle() -> FileHandle? {
        if let handle { return handle }
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: url)
        return handle
    }

    private func rotateIfNeeded() {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? 0
        guard size >= maxBytes else { return }
        try? handle?.close()
        handle = nil
        let rotated = url.appendingPathExtension("1")
        try? FileManager.default.removeItem(at: rotated)
        try? FileManager.default.moveItem(at: url, to: rotated)
    }

    private static let timestamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy/MM/dd HH:mm:ss"
        return f
    }()
}
