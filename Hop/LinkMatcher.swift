import Foundation

/// A saved link, as listed by golink's /.export.
struct Link: Decodable, Equatable {
    let short: String
    let long: String
    let clicks: Int

    enum CodingKeys: String, CodingKey {
        case short = "Short"
        case long = "Long"
        case clicks = "Clicks"
    }

    init(short: String, long: String, clicks: Int = 0) {
        self.short = short
        self.long = long
        self.clicks = clicks
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        short = try c.decode(String.self, forKey: .short)
        long = try c.decode(String.self, forKey: .long)
        clicks = try c.decodeIfPresent(Int.self, forKey: .clicks) ?? 0
    }
}

/// Turns what's typed in the launcher into suggestions and a URL.
enum LinkMatcher {
    /// Parses golink's export: one JSON object per line.
    static func parseExport(_ data: Data) -> [Link] {
        let decoder = JSONDecoder()
        return data.split(separator: UInt8(ascii: "\n")).compactMap {
            try? decoder.decode(Link.self, from: Data($0))
        }
    }

    /// Trims the input, drops a typed "http://", "hop/" or "h/", and turns
    /// "gh react" into "gh/react".
    static func clean(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for scheme in ["http://", "https://"] where s.lowercased().hasPrefix(scheme) {
            s.removeFirst(scheme.count)
        }
        for host in ServerConfig.linkHosts where s.lowercased().hasPrefix(host + "/") {
            s.removeFirst(host.count + 1)
            break
        }
        // A link name can't contain spaces, so a space ends the name.
        let nameEnd = s.firstIndex(of: "/") ?? s.endIndex
        if let space = s[..<nameEnd].firstIndex(where: \.isWhitespace) {
            let rest = s[space...].drop(while: \.isWhitespace)
            s = String(s[..<space]) + "/" + rest
        }
        return s
    }

    /// The link name and anything after it: "gh/facebook/react" gives
    /// ("gh", "facebook/react").
    static func split(_ query: String) -> (name: String, rest: String?) {
        let q = clean(query)
        guard let slash = q.firstIndex(of: "/") else { return (q, nil) }
        let rest = String(q[q.index(after: slash)...])
        return (String(q[..<slash]), rest.isEmpty ? nil : rest)
    }

    /// golink ignores case and hyphens when resolving names.
    static func normalize(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "-", with: "")
    }

    /// Links whose names start with, then contain, the typed name, followed
    /// by links whose addresses contain it. With nothing typed, the most used
    /// links.
    static func suggestions(for query: String, in links: [Link], limit: Int = 6) -> [Link] {
        let name = normalize(split(query).name)
        guard !name.isEmpty else {
            return Array(links.sorted(by: byUse).prefix(limit))
        }
        let prefix = links.filter { normalize($0.short).hasPrefix(name) }
        let contains = links.filter {
            let n = normalize($0.short)
            return !n.hasPrefix(name) && n.contains(name)
        }
        let byAddress = links.filter { isAddressMatch(query, $0) }
        let rank: (Link, Link) -> Bool = { a, b in
            let aExact = normalize(a.short) == name, bExact = normalize(b.short) == name
            if aExact != bExact { return aExact }
            return byUse(a, b)
        }
        return Array((prefix.sorted(by: rank) + contains.sorted(by: byUse) + byAddress.sorted(by: byUse)).prefix(limit))
    }

    /// True if this link turned up only because its address contains what's
    /// typed. Needs two characters, since one matches nearly every address,
    /// and doesn't apply once there's a path after the name.
    static func isAddressMatch(_ query: String, _ link: Link) -> Bool {
        let (rawName, rest) = split(query)
        let typed = rawName.lowercased()
        guard rest == nil, typed.count >= 2, !normalize(link.short).contains(normalize(rawName)) else { return false }
        return bareAddress(link.long).contains(typed)
    }

    /// The address without its scheme or "www.", so "http" doesn't match everything.
    private static func bareAddress(_ long: String) -> String {
        var s = long.lowercased()
        for prefix in ["https://", "http://", "www."] where s.hasPrefix(prefix) {
            s.removeFirst(prefix.count)
        }
        return s
    }

    /// True if the typed name is the start of this link's name, so it's a
    /// safe default to open on Return.
    static func completes(_ query: String, to link: Link) -> Bool {
        let name = normalize(split(query).name)
        return !name.isEmpty && normalize(link.short).hasPrefix(name)
    }

    /// The query with its name replaced by the link's: "sy/x" and syde give
    /// "syde/x".
    static func completing(_ query: String, with link: Link) -> String {
        guard let rest = split(query).rest else { return link.short }
        return link.short + "/" + rest
    }

    /// The address to open for the query, under `base` (http://hop/).
    static func url(for query: String, base: URL) -> URL? {
        let q = clean(query)
        guard !q.isEmpty else { return base }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "?#;")
        let path = q.split(separator: "/", omittingEmptySubsequences: false)
            .map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }
            .joined(separator: "/")
        var root = base.absoluteString
        if !root.hasSuffix("/") { root += "/" }
        return URL(string: root + path)
    }

    private static func byUse(_ a: Link, _ b: Link) -> Bool {
        if a.clicks != b.clicks { return a.clicks > b.clicks }
        return a.short.lowercased() < b.short.lowercased()
    }
}
