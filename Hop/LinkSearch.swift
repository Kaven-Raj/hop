import Foundation

/// How a suggestion matched, best first.
enum MatchTier: Int, Comparable {
    case prefix, contains, fuzzy, typo, address
    /// Nothing typed yet: the most used links.
    case mostUsed

    static func < (a: MatchTier, b: MatchTier) -> Bool { a.rawValue < b.rawValue }
}

struct LinkMatch: Equatable {
    let link: Link
    let tier: MatchTier
}

/// Searches one set of links as the user types. ASCII links are matched as
/// bytes; others fall back to `LinkMatcher`'s string checks.
///
/// `search` reuses scratch state, so call it from one thread at a time.
final class LinkSearch: @unchecked Sendable {
    private struct Entry {
        let link: Link
        /// Lowercased name, for breaking ties alphabetically.
        let sortName: String
        /// Name and address are plain ASCII, so the byte checks apply.
        let ascii: Bool
        /// Lowercased name as written ("gh-react").
        let name: [UInt8]
        /// Lowercased name without hyphens ("ghreact"), as golink compares names.
        let norm: [UInt8]
        /// Whether each byte of `name` starts a word.
        let wordStart: [Bool]
        /// Letters (anything but - . _) in `name[0..<x]`, for x in 0...name.count.
        let lettersBefore: [Int]
        /// Lowercased address without its scheme or "www.".
        let address: [UInt8]

        /// The same prepared name and address, with the link's latest click count.
        func updating(_ link: Link) -> Entry {
            Entry(link: link, sortName: sortName, ascii: ascii, name: name, norm: norm,
                  wordStart: wordStart, lettersBefore: lettersBefore, address: address)
        }
    }

    private struct Query {
        let rawName: String
        let hasPath: Bool
        /// Normalized name, as a string and as bytes.
        let name: String
        let nameBytes: [UInt8]
        /// The name lowercased with hyphens kept, for searching addresses.
        let typed: String
        let typedBytes: [UInt8]
        let ascii: Bool
        let fuzzy: Bool
        let maxTypos: Int
        let searchAddresses: Bool
    }

    private let entries: [Entry]
    /// Entry indices, most used first, for an empty query.
    private let byUse: [Int]

    // Kept between searches so a growing query can skip links already ruled out.
    private var previous: Query?
    private var candidates: [Int] = []
    private var stillPossible: [Int] = []

    // Scratch rows, grown as needed and reused.
    private var rowA: [Int] = []
    private var rowB: [Int] = []
    private var dist0: [Int] = []
    private var dist1: [Int] = []
    private var dist2: [Int] = []

    private static let invalid = Int.min / 4
    /// The most typos allowed at any length; a link further off can't come back.
    private static let typoCeiling = 2

    /// Links with the same name and address as one in `previous` reuse its prepared form.
    init(_ links: [Link] = [], reusing previous: LinkSearch? = nil) {
        var known: [String: Entry] = [:]
        if let previous {
            known.reserveCapacity(previous.entries.count)
            for entry in previous.entries { known[entry.link.short] = entry }
        }
        let prepared = links.map { link in
            if let old = known[link.short], old.link.long == link.long { return old.updating(link) }
            return Self.prepare(link)
        }
        entries = prepared
        byUse = prepared.indices.sorted { Self.ranksAhead(prepared[$0], prepared[$1]) }
    }

    func search(_ query: String, limit: Int = 6) -> [LinkMatch] {
        let (rawName, rest) = LinkMatcher.split(query)
        let name = LinkMatcher.normalize(rawName)
        guard !name.isEmpty else {
            previous = nil
            return byUse.prefix(limit).map { LinkMatch(link: entries[$0].link, tier: .mostUsed) }
        }
        let typed = rawName.lowercased()
        let q = Query(rawName: rawName, hasPath: rest != nil, name: name, nameBytes: Array(name.utf8),
                      typed: typed, typedBytes: Array(typed.utf8), ascii: typed.utf8.allSatisfy { $0 < 0x80 },
                      fuzzy: name.count >= LinkMatcher.minFuzzyLength, maxTypos: name.count >= 5 ? 2 : 1,
                      searchAddresses: rest == nil && typed.count >= 2)

        // Links that didn't match the previous query, and were too many typos
        // away, can't match a longer one either.
        let narrow = previous.map { p in
            p.fuzzy && p.ascii && q.ascii && !p.hasPath && !q.hasPath && q.typedBytes.starts(with: p.typedBytes)
        } ?? false
        if !narrow {
            candidates.removeAll(keepingCapacity: true)
            candidates.append(contentsOf: entries.indices)
        }

        var top: [(tier: MatchTier, key: Int, index: Int)] = []
        top.reserveCapacity(limit + 1)
        stillPossible.removeAll(keepingCapacity: true)

        for index in candidates {
            let entry = entries[index]
            let (tier, key, possible) = entry.ascii && q.ascii ? classifyBytes(entry, q) : classifyStrings(entry, q)
            if possible { stillPossible.append(index) }
            guard let tier else { continue }
            insert((tier, key, index), into: &top, limit: limit)
        }

        swap(&candidates, &stillPossible)
        previous = q
        return top.map { LinkMatch(link: entries[$0.index].link, tier: $0.tier) }
    }

    // MARK: - Ranking

    private func insert(_ item: (tier: MatchTier, key: Int, index: Int),
                        into top: inout [(tier: MatchTier, key: Int, index: Int)], limit: Int) {
        func ahead(_ a: (tier: MatchTier, key: Int, index: Int), _ b: (tier: MatchTier, key: Int, index: Int)) -> Bool {
            if a.tier != b.tier { return a.tier < b.tier }
            if a.key != b.key { return a.key < b.key }
            return Self.ranksAhead(entries[a.index], entries[b.index])
        }
        if top.count == limit, let last = top.last, !ahead(item, last) { return }
        var at = top.count
        while at > 0, ahead(item, top[at - 1]) { at -= 1 }
        top.insert(item, at: at)
        if top.count > limit { top.removeLast() }
    }

    /// More clicks first, then alphabetical.
    private static func ranksAhead(_ a: Entry, _ b: Entry) -> Bool {
        if a.link.clicks != b.link.clicks { return a.link.clicks > b.link.clicks }
        return a.sortName < b.sortName
    }

    // MARK: - Matching

    /// The tier and sort key for one link, and whether it could still match
    /// if more letters are typed.
    private func classifyBytes(_ e: Entry, _ q: Query) -> (MatchTier?, Int, Bool) {
        let typed = q.nameBytes
        if e.norm.starts(with: typed) { return (.prefix, e.norm.count == typed.count ? 0 : 1, true) }
        if Self.contains(e.norm, typed) { return (.contains, 0, true) }
        var possible = !q.fuzzy
        if q.fuzzy {
            if Self.inOrder(typed, e.norm), let score = fuzzyScore(typed, e) { return (.fuzzy, -score, true) }
            let d = typoDistance(typed, e.norm)
            if d <= q.maxTypos { return (.typo, d, true) }
            possible = d <= Self.typoCeiling
        }
        if q.searchAddresses, Self.contains(e.address, q.typedBytes) { return (.address, 0, true) }
        return (nil, 0, possible)
    }

    /// The same checks on strings, for names or addresses that aren't plain ASCII.
    private func classifyStrings(_ e: Entry, _ q: Query) -> (MatchTier?, Int, Bool) {
        let n = LinkMatcher.normalize(e.link.short)
        if n.hasPrefix(q.name) { return (.prefix, n == q.name ? 0 : 1, true) }
        if n.contains(q.name) { return (.contains, 0, true) }
        var possible = !q.fuzzy
        if q.fuzzy {
            if let score = LinkMatcher.subsequence(q.name, in: e.link.short, wordStart: true)?.score {
                return (.fuzzy, -score, true)
            }
            let d = LinkMatcher.prefixDistance(q.name, n)
            if d <= q.maxTypos { return (.typo, d, true) }
            possible = d <= Self.typoCeiling
        }
        if q.searchAddresses, LinkMatcher.bareAddress(e.link.long).contains(q.typed) { return (.address, 0, true) }
        return (nil, 0, possible)
    }

    /// `LinkMatcher.subsequence`'s score in one pass per typed letter. A jump
    /// from k to j costs lettersBefore[j] - lettersBefore[k+1], so the best
    /// jump into j is a running max of best[k] + lettersBefore[k+1].
    private func fuzzyScore(_ q: [UInt8], _ e: Entry) -> Int? {
        let name = e.name, m = q.count, n = name.count
        guard m > 0, m <= n else { return nil }
        let invalid = Self.invalid
        if rowA.count < n { rowA = Array(repeating: invalid, count: n); rowB = rowA }

        return rowA.withUnsafeMutableBufferPointer { a in
            rowB.withUnsafeMutableBufferPointer { b in
                name.withUnsafeBufferPointer { name in
                    e.wordStart.withUnsafeBufferPointer { start in
                        e.lettersBefore.withUnsafeBufferPointer { letters in
                            var prev = a, cur = b
                            func gain(_ j: Int) -> Int { start[j] ? (j == 0 ? 26 : 24) : 16 }
                            func isLetter(_ c: UInt8) -> Bool { c != 0x2D && c != 0x2E && c != 0x5F }

                            for j in 0..<n {
                                cur[j] = name[j] == q[0] && start[j] ? gain(j) - min(j, 3) : invalid
                            }
                            for i in 1..<m {
                                swap(&prev, &cur)
                                let letter = q[i]
                                var jump = invalid
                                for j in 0..<n {
                                    var value = invalid
                                    if j >= i, name[j] == letter {
                                        var best = jump == invalid ? invalid : jump - letters[j]
                                        var k = j - 1
                                        while k >= 0 {
                                            if prev[k] != invalid { best = max(best, prev[k] + 12) }
                                            if isLetter(name[k]) { break }
                                            k -= 1
                                        }
                                        if best != invalid { value = best + gain(j) }
                                    }
                                    cur[j] = value
                                    if prev[j] != invalid { jump = max(jump, prev[j] + letters[j + 1]) }
                                }
                            }

                            var top = invalid
                            for j in 0..<n where cur[j] > top { top = cur[j] }
                            return top == invalid ? nil : top - (n - m) / 4
                        }
                    }
                }
            }
        }
    }

    /// `LinkMatcher.prefixDistance`, capped at `typoCeiling + 1` so it can stop early.
    private func typoDistance(_ a: [UInt8], _ name: [UInt8]) -> Int {
        let over = Self.typoCeiling + 1
        guard !a.isEmpty else { return 0 }
        let width = min(name.count, a.count + 2)
        guard width > 0 else { return min(a.count, over) }
        if dist0.count <= width {
            dist0 = Array(repeating: 0, count: width + 1); dist1 = dist0; dist2 = dist0
        }
        return dist0.withUnsafeMutableBufferPointer { r0 in
            dist1.withUnsafeMutableBufferPointer { r1 in
                dist2.withUnsafeMutableBufferPointer { r2 in
                    var older = r0, prev = r1, row = r2
                    for j in 0...width { prev[j] = j }
                    for i in 1...a.count {
                        row[0] = i
                        var rowMin = i
                        for j in 1...width {
                            let cost = a[i - 1] == name[j - 1] ? 0 : 1
                            var v = min(prev[j] + 1, row[j - 1] + 1, prev[j - 1] + cost)
                            if i > 1, j > 1, a[i - 1] == name[j - 2], a[i - 2] == name[j - 1] {
                                v = min(v, older[j - 2] + 1)
                            }
                            row[j] = v
                            rowMin = min(rowMin, v)
                        }
                        // Rows never get better, so once one is past the ceiling, stop.
                        if rowMin >= over { return over }
                        let spare = older
                        older = prev
                        prev = row
                        row = spare
                    }
                    var best = over
                    for j in 0...width { best = min(best, prev[j]) }
                    return best
                }
            }
        }
    }

    private static func inOrder(_ q: [UInt8], _ s: [UInt8]) -> Bool {
        var next = 0
        for c in s where next < q.count && c == q[next] { next += 1 }
        return next == q.count
    }

    private static func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty else { return true }
        guard needle.count <= haystack.count else { return false }
        return haystack.withUnsafeBytes { h in
            needle.withUnsafeBytes { n in
                memmem(h.baseAddress, h.count, n.baseAddress, n.count) != nil
            }
        }
    }

    // MARK: - Preparing links

    private static func prepare(_ link: Link) -> Entry {
        let original = Array(link.short.utf8)
        let address = LinkMatcher.bareAddress(link.long)
        let ascii = original.allSatisfy { $0 < 0x80 } && link.long.utf8.allSatisfy { $0 < 0x80 }
        let name = original.map { $0 >= 0x41 && $0 <= 0x5A ? $0 + 32 : $0 }

        func isSeparator(_ c: UInt8) -> Bool { c == 0x2D || c == 0x2E || c == 0x5F }
        func isLower(_ c: UInt8) -> Bool { c >= 0x61 && c <= 0x7A }
        func isUpper(_ c: UInt8) -> Bool { c >= 0x41 && c <= 0x5A }
        let wordStart = original.indices.map { j in
            j == 0 || isSeparator(original[j - 1]) || (isLower(original[j - 1]) && isUpper(original[j]))
        }
        var letters = [0]
        for c in original { letters.append(letters.last! + (isSeparator(c) ? 0 : 1)) }

        return Entry(link: link, sortName: link.short.lowercased(), ascii: ascii, name: name,
                     norm: name.filter { $0 != 0x2D }, wordStart: wordStart,
                     lettersBefore: letters, address: Array(address.utf8))
    }
}
