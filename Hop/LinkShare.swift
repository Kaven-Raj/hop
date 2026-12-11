import Foundation

/// A `.hop` file: links someone chose to share, without click counts,
/// owners or dates.
struct LinkFile: Codable {
    struct Entry: Codable, Equatable {
        let short: String
        let long: String
    }

    static let formatName = "hop-links"
    static let currentVersion = 1
    static let fileExtension = "hop"
    static let maxFileSize = 5 * 1024 * 1024

    var format = LinkFile.formatName
    var version = LinkFile.currentVersion
    var links: [Entry]

    init(links: [Entry]) {
        self.links = links
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    enum ReadError: LocalizedError {
        case tooLarge, unreadable, newerVersion(Int), empty

        var errorDescription: String? {
            switch self {
            case .tooLarge: "The file is too large to be a list of links."
            case .unreadable: "This isn't a Hop links file."
            case .newerVersion(let v): "This file was made by a newer version of Hop (format \(v)). Update Hop to import it."
            case .empty: "The file doesn't contain any links."
            }
        }
    }

    /// Reads a `.hop` file, or a golink `/.export` backup (one JSON object per line).
    static func read(_ data: Data) throws -> [Entry] {
        guard data.count <= maxFileSize else { throw ReadError.tooLarge }
        let entries: [Entry]
        if let file = try? JSONDecoder().decode(LinkFile.self, from: data), file.format == formatName {
            guard file.version <= currentVersion else { throw ReadError.newerVersion(file.version) }
            entries = file.links
        } else {
            let exported = LinkMatcher.parseExport(data)
            guard !exported.isEmpty else { throw ReadError.unreadable }
            entries = exported.map { Entry(short: $0.short, long: $0.long) }
        }
        guard !entries.isEmpty else { throw ReadError.empty }
        return entries
    }

    /// A file name for sharing these links.
    static func suggestedName(for links: [Entry]) -> String {
        if links.count == 1 { return "\(ServerConfig.linkHost)-\(links[0].short).\(fileExtension)" }
        return "Hop Links.\(fileExtension)"
    }
}

/// What importing one link from a file would do.
struct ImportItem: Identifiable {
    enum Kind: Equatable {
        case new
        case same
        case conflict(existing: String)
        case invalid(String)
    }

    let id: Int
    let entry: LinkFile.Entry
    let kind: Kind
    /// For new links: add it. For conflicts: replace yours.
    var include: Bool

    var isActionable: Bool {
        switch kind {
        case .new, .conflict: true
        case .same, .invalid: false
        }
    }
}

enum LinkImport {
    static let maxLongLength = 4096

    /// Why golink or Hop would refuse this link, if it would.
    static func problem(with entry: LinkFile.Entry) -> String? {
        // golink's own rule for short names.
        if entry.short.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_\-.]*$"#, options: .regularExpression) == nil {
            return "Names can only use letters, numbers, dashes, dots and underscores."
        }
        let long = entry.long
        let lower = long.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else {
            return "Only http and https links can be imported."
        }
        if long.count > maxLongLength { return "The URL is too long." }
        if long.contains(where: { $0.isWhitespace || $0.isNewline }) { return "The URL contains spaces." }
        if lower.hasPrefix("https://") ? long.count <= 8 : long.count <= 7 { return "The URL is empty." }
        return nil
    }

    /// Compares a file's links with the ones already saved. Conflicts default
    /// to keeping yours; new links default to being added.
    static func plan(_ entries: [LinkFile.Entry], existing: [Link]) -> [ImportItem] {
        var saved: [String: Link] = [:]
        for link in existing { saved[key(link.short)] = link }
        var seen = Set<String>()
        return entries.enumerated().map { index, entry in
            let entry = LinkFile.Entry(short: entry.short.trimmingCharacters(in: .whitespaces),
                                       long: entry.long.trimmingCharacters(in: .whitespaces))
            if let problem = problem(with: entry) {
                return ImportItem(id: index, entry: entry, kind: .invalid(problem), include: false)
            }
            let k = key(entry.short)
            guard seen.insert(k).inserted else {
                return ImportItem(id: index, entry: entry, kind: .invalid("Listed more than once in this file."),
                                  include: false)
            }
            guard let mine = saved[k] else {
                return ImportItem(id: index, entry: entry, kind: .new, include: true)
            }
            if mine.long == entry.long {
                return ImportItem(id: index, entry: entry, kind: .same, include: false)
            }
            return ImportItem(id: index, entry: entry, kind: .conflict(existing: mine.long), include: false)
        }
    }

    /// golink treats names case-insensitively and ignores dashes.
    static func key(_ short: String) -> String {
        LinkMatcher.normalize(short)
    }
}

/// Reads and saves links through golink's own HTTP endpoints.
struct GolinkClient {
    enum ClientError: LocalizedError {
        case server(String)

        var errorDescription: String? {
            switch self {
            case .server(let message): message
            }
        }
    }

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 5
        return URLSession(configuration: config)
    }()

    private static func formEncode(_ value: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    func links() async throws -> [Link] {
        let url = ServerConfig.localURL.appendingPathComponent(".export")
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ClientError.server("golink didn't return your links.")
        }
        return LinkMatcher.parseExport(data)
    }

    /// Adds a link, or replaces the one with the same name.
    func save(_ entry: LinkFile.Entry) async throws {
        var request = URLRequest(url: ServerConfig.localURL)
        request.httpMethod = "POST"
        // golink accepts requests carrying this header without a form token;
        // browsers can't set it, so web pages can't use this route.
        request.setValue("1", forHTTPHeaderField: "Sec-Golink")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("short=\(Self.formEncode(entry.short))&long=\(Self.formEncode(entry.long))".utf8)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let message = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ClientError.server(message?.isEmpty == false ? message! : "golink returned status \(status).")
        }
    }
}
