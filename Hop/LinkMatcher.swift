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

    /// True if golink would save a link by this name: a letter, digit or
    /// underscore, then those or - and . (golink's `^\w[\w\-\.]*$`). Other
    /// names can reach golink's own pages, like .export or foo+.
    static func isValidName(_ name: String) -> Bool {
        func isWord(_ c: UInt8) -> Bool {
            (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F
        }
        let bytes = Array(name.utf8)
        guard let first = bytes.first, isWord(first) else { return false }
        return bytes.dropFirst().allSatisfy { isWord($0) || $0 == 0x2D || $0 == 0x2E }
    }

    /// Fuzzy and typo matching start at this many letters; fewer match too much.
    static let minFuzzyLength = 3

    // MARK: - Fuzzy matching

    /// Finds the typed letters in order within `name` and scores the match:
    /// adjacent letters and word starts score higher, skipped letters cost.
    /// With `wordStart`, the first letter must begin a word.
    static func subsequence(_ typed: String, in name: String,
                            wordStart: Bool) -> (score: Int, positions: [Int])? {
        let q = Array(typed.lowercased()), n = Array(name)
        let lower = n.map { Character($0.lowercased()) }
        let m = q.count, len = n.count
        guard m > 0, m <= len else { return nil }
        // Quick check that the letters appear in order at all, before scoring.
        var next = 0
        for ch in lower where next < m && ch == q[next] { next += 1 }
        guard next == m else { return nil }

        func isWordStart(_ j: Int) -> Bool {
            j == 0 || "-._".contains(n[j - 1]) || (n[j - 1].isLowercase && n[j].isUppercase)
        }
        // letters[x]: letters (not - . _) in n[0..<x].
        var letters = [0]
        for ch in n { letters.append(letters.last! + ("-._".contains(ch) ? 0 : 1)) }

        // best[i][j]: top score with q[i] matched at n[j]; from[i][j] is where q[i-1] went.
        var best = Array(repeating: Array(repeating: Int.min, count: len), count: m)
        var from = Array(repeating: Array(repeating: -1, count: len), count: m)
        for i in 0..<m {
            for j in i..<len where lower[j] == q[i] {
                var gain = 16
                if isWordStart(j) { gain += j == 0 ? 10 : 8 }
                if i == 0 {
                    if wordStart && !isWordStart(j) { continue }
                    best[0][j] = gain - min(j, 3)
                    continue
                }
                for k in (i - 1)..<j where best[i - 1][k] != Int.min {
                    let skipped = letters[j] - letters[k + 1]
                    // Only separators between them still counts as adjacent.
                    let score = best[i - 1][k] + gain + (skipped == 0 ? 12 : -skipped)
                    if score > best[i][j] {
                        best[i][j] = score
                        from[i][j] = k
                    }
                }
            }
        }

        guard let end = (0..<len).filter({ best[m - 1][$0] != Int.min }).max(by: { best[m - 1][$0] < best[m - 1][$1] })
        else { return nil }
        var positions = [end]
        var j = end
        for i in stride(from: m - 1, to: 0, by: -1) {
            j = from[i][j]
            positions.insert(j, at: 0)
        }
        // Shorter names win ties: "sde" fits "syde" better than "syde-notes".
        return (best[m - 1][end] - (len - m) / 4, positions)
    }

    /// The fewest single-letter edits (insert, delete, change, or swap two
    /// neighbours) that turn `typed` into the start of `name`, so "lern"
    /// is one edit from "learning".
    static func prefixDistance(_ typed: String, _ name: String) -> Int {
        prefixDistance(Array(typed.unicodeScalars), Array(name.unicodeScalars))
    }

    private static func prefixDistance(_ a: [Unicode.Scalar], _ b: [Unicode.Scalar]) -> Int {
        guard !a.isEmpty else { return 0 }
        guard !b.isEmpty else { return a.count }
        // Only the start of the name matters, so stop a few letters past the typed length.
        let b2 = Array(b.prefix(a.count + 2))
        var older = [Int](), prev = Array(0...b2.count)
        for i in 1...a.count {
            var row = [i] + Array(repeating: 0, count: b2.count)
            for j in 1...b2.count {
                let cost = a[i - 1] == b2[j - 1] ? 0 : 1
                row[j] = min(prev[j] + 1, row[j - 1] + 1, prev[j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b2[j - 2], a[i - 2] == b2[j - 1] {
                    row[j] = min(row[j], older[j - 2] + 1)
                }
            }
            older = prev
            prev = row
        }
        return prev.min()!
    }

    // MARK: - Highlighting

    /// Which letters to mark in a suggestion: positions in the link's name,
    /// or the part of its address that matched.
    struct Highlight: Equatable {
        var name: [Int] = []
        var address: Range<String.Index>?
    }

    static func highlight(_ query: String, _ link: Link, tier: MatchTier) -> Highlight {
        let typed = normalize(split(query).name)
        switch tier {
        case .mostUsed, .typo:
            // Typo matches have nothing to mark.
            return Highlight()
        case .address:
            let long = link.long
            var start = long.startIndex
            for prefix in ["https://", "http://", "www."] where long[start...].lowercased().hasPrefix(prefix) {
                start = long.index(start, offsetBy: prefix.count)
            }
            let raw = split(query).name
            return Highlight(address: long.range(of: raw, options: .caseInsensitive, range: start..<long.endIndex))
        case .prefix, .contains, .fuzzy:
            // Fuzzy matches start at a word, so mark the letters that matched that way.
            return Highlight(name: subsequence(typed, in: link.short, wordStart: tier == .fuzzy)?.positions ?? [])
        }
    }

    /// The address without its scheme or "www.", so "http" doesn't match everything.
    static func bareAddress(_ long: String) -> String {
        var s = long.lowercased()
        for prefix in ["https://", "http://", "www."] where s.hasPrefix(prefix) {
            s.removeFirst(prefix.count)
        }
        return s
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
}
