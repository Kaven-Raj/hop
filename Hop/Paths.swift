import Foundation

/// Network settings for the local golink server.
enum ServerConfig {
    /// The only place the server port is defined.
    static let port = 18080
    static let host = "127.0.0.1"
    static var listenAddress: String { "\(host):\(port)" }
    static var localURL: URL { URL(string: "http://\(listenAddress)/")! }

    /// The names links can be typed under, as in hop/foo or h/foo. The first
    /// is the one Hop shows and opens.
    static let linkHosts = ["hop", "h"]
    static var linkHost: String { linkHosts[0] }
    static var linkURL: URL { URL(string: "http://\(linkHost)/")! }
}

/// File locations used by Hop.
enum Paths {
    static let appSupport: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Hop", isDirectory: true)

    static let logsDirectory: URL = FileManager.default
        .urls(for: .libraryDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Logs/Hop", isDirectory: true)

    static var database: URL { appSupport.appendingPathComponent("golink.db") }
    static var pidFile: URL { appSupport.appendingPathComponent("golink.pid") }
    static var serverLog: URL { logsDirectory.appendingPathComponent("golink.log") }

    /// The golink binary bundled in Hop.app.
    static var golinkBinary: URL? {
        Bundle.main.url(forResource: "golink", withExtension: nil)
    }

    static func ensureDirectories() throws {
        for dir in [appSupport, logsDirectory] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}
