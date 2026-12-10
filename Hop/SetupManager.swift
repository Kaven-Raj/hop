import AppKit
import Foundation

/// Detects, installs and removes the system changes that make http://hop/
/// work: a hosts entry, and a LaunchDaemon that forwards 127.0.0.1:80 to
/// golink.
///
/// Detection never needs a password. Installing and removing run the
/// bundled setup.sh / teardown.sh under a single admin prompt.
@MainActor
final class SetupManager: ObservableObject {
    enum HostsStatus: Equatable {
        /// Hop's marked entry is present.
        case hop
        /// Someone else's entry maps the name to 127.0.0.1, which works too.
        case existingLoopback
        /// Someone else's entry maps the name elsewhere; Hop leaves it alone.
        case existingOther(address: String)
        case missing
    }

    enum ForwardingStatus: Equatable {
        case works
        case fails
        /// Can't tell, because the server isn't running.
        case unknown
    }

    @Published private(set) var hosts: HostsStatus = .missing
    @Published private(set) var daemonInstalled = false
    @Published private(set) var forwarding: ForwardingStatus = .unknown

    static let hostsFile = URL(fileURLWithPath: "/etc/hosts")
    static let daemonPlist = URL(fileURLWithPath: "/Library/LaunchDaemons/com.hop.forwarder.plist")

    private let log: LogWriter

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 2
        return URLSession(configuration: config)
    }()

    init(log: LogWriter) {
        self.log = log
    }

    var hostsResolvesLocally: Bool { hosts == .hop || hosts == .existingLoopback }

    /// The hosts entry and forwarder are in place, and links haven't been
    /// seen to fail.
    var isComplete: Bool { hostsResolvesLocally && daemonInstalled && forwarding != .fails }

    /// http://hop/ has been seen reaching golink.
    var isVerified: Bool { isComplete && forwarding == .works }

    /// Anything Hop installed is present, so Remove Setup has work to do.
    var hasAnythingInstalled: Bool { hosts == .hop || daemonInstalled }

    /// Setup ran before but links aren't working now.
    var needsRepair: Bool { hasAnythingInstalled && !isComplete }

    /// The address to open for golink's UI.
    var serverURL: URL { isComplete ? ServerConfig.linkURL : ServerConfig.localURL }

    // MARK: - Detection

    /// Re-reads setup state. If `serverRunning`, also checks that
    /// http://hop/ actually reaches golink.
    func refresh(serverRunning: Bool) async {
        hosts = Self.readHostsStatus()
        daemonInstalled = FileManager.default.fileExists(atPath: Self.daemonPlist.path)

        guard serverRunning, hostsResolvesLocally, daemonInstalled else {
            forwarding = .unknown
            return
        }
        let works = await probeLinkHost()
        let status: ForwardingStatus = works ? .works : .fails
        if status != forwarding, status == .fails {
            log.note("\(ServerConfig.linkURL) is not reaching golink; setup may need repair")
        }
        forwarding = status
    }

    private static func readHostsStatus() -> HostsStatus {
        guard let text = try? String(contentsOf: hostsFile, encoding: .utf8) else { return .missing }
        var otherAddress: String?
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if line == "# BEGIN Hop" { return .hop }
            let content = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let fields = content.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count >= 2,
                  fields.dropFirst().contains(where: { $0.lowercased() == ServerConfig.linkHost }) else { continue }
            let address = String(fields[0])
            if address == "127.0.0.1" { return .existingLoopback }
            otherAddress = otherAddress ?? address
        }
        if let otherAddress { return .existingOther(address: otherAddress) }
        return .missing
    }

    /// True if http://hop/ returns golink's home page.
    private func probeLinkHost() async -> Bool {
        do {
            let (data, response) = try await session.data(from: ServerConfig.linkURL)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return false }
            return String(decoding: data, as: UTF8.self).contains("/.static/base.css")
        } catch {
            return false
        }
    }

    // MARK: - Install and remove

    enum PrivilegedResult {
        case succeeded
        case cancelled
        case failed(String)
    }

    /// Runs setup.sh as root. Returns after the admin prompt is answered.
    func install() -> PrivilegedResult {
        log.note("Running setup")
        return runPrivileged(
            script: "setup",
            arguments: [String(ServerConfig.port), ServerConfig.linkHost],
            prompt: "Hop needs your password once to make \(ServerConfig.linkHost)/ links work on this Mac."
        )
    }

    /// Runs teardown.sh as root. Leaves the link database untouched.
    func remove() -> PrivilegedResult {
        log.note("Removing setup")
        return runPrivileged(
            script: "teardown",
            arguments: [],
            prompt: "Hop needs your password to remove its \(ServerConfig.linkHost)/ setup."
        )
    }

    private func runPrivileged(script: String, arguments: [String], prompt: String) -> PrivilegedResult {
        guard let path = Bundle.main.path(forResource: script, ofType: "sh") else {
            log.note("\(script).sh is missing from the app bundle")
            return .failed("\(script).sh is missing from the app")
        }
        let command = (["/bin/bash", path] + arguments).map(Self.shellQuote).joined(separator: " ")
        let source = """
        do shell script "\(Self.appleScriptEscape(command))" \
        with prompt "\(Self.appleScriptEscape(prompt))" \
        with administrator privileges
        """

        var errorInfo: NSDictionary?
        let output = NSAppleScript(source: source)?.executeAndReturnError(&errorInfo)

        if let errorInfo {
            let number = errorInfo[NSAppleScript.errorNumber] as? Int ?? 0
            let message = errorInfo[NSAppleScript.errorMessage] as? String ?? "unknown error"
            if number == -128 {
                log.note("\(script) cancelled at the password prompt")
                return .cancelled
            }
            log.note("\(script) failed (\(number)): \(message)")
            return .failed(message)
        }
        for line in (output?.stringValue ?? "").split(whereSeparator: \.isNewline) {
            log.note("\(script): \(line)")
        }
        return .succeeded
    }

    private static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func appleScriptEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
