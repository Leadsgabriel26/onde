import Foundation

struct LyricLine: Identifiable, Hashable {
    let id: Int
    let time: Double
    let text: String
}

enum LyricsResult {
    case synced([LyricLine])
    case plain(String)
    case instrumental
    case notFound
}

/// Paroles via LRCLIB (gratuit, sans clé), avec cache en mémoire.
actor LyricsService {
    static let shared = LyricsService()
    private var cache: [String: LyricsResult] = [:]
    private var inflight: [String: Task<LyricsResult, Never>] = [:]

    /// Résultat déjà connu (affichage immédiat, sans attente).
    func cached(_ id: String) -> LyricsResult? { cache[id] }

    func lyrics(for song: Song) async -> LyricsResult {
        if let c = cache[song.id] { return c }
        if let t = inflight[song.id] { return await t.value }
        let t = Task { await self.fetch(song) }
        inflight[song.id] = t
        let r = await t.value
        inflight[song.id] = nil
        cache[song.id] = r
        return r
    }

    private func fetch(_ song: Song) async -> LyricsResult {
        let artist = song.artists.first?.name ?? ""
        var comps = URLComponents(string: "https://lrclib.net/api/get")!
        var q = [URLQueryItem(name: "track_name", value: clean(song.title)), URLQueryItem(name: "artist_name", value: artist)]
        if song.duration > 0 { q.append(URLQueryItem(name: "duration", value: String(song.duration))) }
        comps.queryItems = q
        if let j = await get(comps.url!), j.exists { return result(j) }
        var s = URLComponents(string: "https://lrclib.net/api/search")!
        s.queryItems = [URLQueryItem(name: "track_name", value: clean(song.title)), URLQueryItem(name: "artist_name", value: artist)]
        if let arr = await get(s.url!) {
            let match = arr.array.first { x in
                song.duration == 0 || abs((x["duration"].double ?? 0) - Double(song.duration)) < 4
            }
            if let m = match { return result(m) }
        }
        return .notFound
    }

    private func clean(_ t: String) -> String {
        var s = t
        if let r = s.range(of: #"\s*[\(\[](feat|ft|prod|official|clip|lyrics?|audio)[^\)\]]*[\)\]]"#, options: [.regularExpression, .caseInsensitive]) {
            s.removeSubrange(r)
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    private func get(_ url: URL) async -> J? {
        var req = URLRequest(url: url)
        req.setValue("Onde/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 10
        guard let res = try? await URLSession.shared.data(for: req) else { return nil }
        guard let http = res.1 as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        return J.parse(res.0)
    }

    private func result(_ j: J) -> LyricsResult {
        if j["instrumental"].v as? Bool == true { return .instrumental }
        if let synced = j["syncedLyrics"].string, !synced.isEmpty {
            let lines = Self.parseLRC(synced)
            if lines.count > 2 { return .synced(lines) }
        }
        if let plain = j["plainLyrics"].string, !plain.isEmpty { return .plain(plain) }
        return .notFound
    }

    static func parseLRC(_ text: String) -> [LyricLine] {
        var out: [(Double, String)] = []
        let re = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]"#)
        for raw in text.components(separatedBy: .newlines) {
            let ns = raw as NSString
            let matches = re.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let content = re.stringByReplacingMatches(in: raw, range: NSRange(location: 0, length: ns.length), withTemplate: "")
                .trimmingCharacters(in: .whitespaces)
            for m in matches {
                let min = Double(ns.substring(with: m.range(at: 1))) ?? 0
                let sec = Double(ns.substring(with: m.range(at: 2)).replacingOccurrences(of: ":", with: ".")) ?? 0
                out.append((min * 60 + sec, content))
            }
        }
        out.sort { $0.0 < $1.0 }
        return out.enumerated().map { LyricLine(id: $0.offset, time: $0.element.0, text: $0.element.1) }
    }
}
