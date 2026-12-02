import Foundation

/// Lecture de listes de titres (export Soundiiz CSV / TXT / JSON, ou texte collé).
enum TrackListParser {
    struct Entry: Hashable {
        var title: String
        var artist: String
        var query: String { [title, artist].filter { !$0.isEmpty }.joined(separator: " ") }
    }

    static func parse(_ text: String) -> [Entry] {
        let t = text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("[") || t.hasPrefix("{"), let j = parseJSON(t), !j.isEmpty { return j }
        let lines = t.split(separator: "\n").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let first = lines.first else { return [] }
        let sep: Character = first.filter({ $0 == ";" }).count > first.filter({ $0 == "," }).count ? ";" : ","
        let header = csvFields(first, sep).map { $0.lowercased() }
        let ti = header.firstIndex { ["title", "titre", "track", "track name", "name", "nom", "song"].contains($0) }
        let ai = header.firstIndex { ["artist", "artiste", "artists", "artist name", "artist(s)", "interprète"].contains($0) }
        var out: [Entry] = []
        if let ti {
            // CSV avec en-tête (format Soundiiz : title, artist, album, isrc…)
            for l in lines.dropFirst() {
                let f = csvFields(l, sep)
                guard ti < f.count else { continue }
                let artist = ai.flatMap { $0 < f.count ? f[$0] : nil } ?? ""
                out.append(Entry(title: f[ti], artist: artist))
            }
        } else {
            // Une ligne par titre : « Titre - Artiste », « Artiste – Titre », ou juste le titre.
            for l in lines {
                var line = l.trimmingCharacters(in: .whitespaces)
                if let r = line.range(of: #"^\d+[\.\)]\s*"#, options: .regularExpression) { line.removeSubrange(r) }
                let parts = line.components(separatedBy: CharacterSet(charactersIn: "-–—")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                if parts.count >= 2 {
                    out.append(Entry(title: parts[0], artist: parts[1...].joined(separator: " ")))
                } else if !line.isEmpty {
                    out.append(Entry(title: line, artist: ""))
                }
            }
        }
        var seen = Set<String>()
        return out.filter { !$0.title.isEmpty && seen.insert($0.query.lowercased()).inserted }
    }

    private static func parseJSON(_ t: String) -> [Entry]? {
        guard let data = t.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }
        var arr: [Any] = []
        if let a = obj as? [Any] { arr = a }
        if let d = obj as? [String: Any] {
            arr = (d["tracks"] as? [Any]) ?? (d["items"] as? [Any]) ?? (d["songs"] as? [Any]) ?? []
        }
        return arr.compactMap { x -> Entry? in
            guard let d = x as? [String: Any] else { return nil }
            let title = (d["title"] ?? d["name"] ?? d["track"]) as? String ?? ""
            var artist = (d["artist"] ?? d["artists"]) as? String ?? ""
            if artist.isEmpty, let list = d["artists"] as? [Any] {
                artist = list.compactMap { ($0 as? String) ?? (($0 as? [String: Any])?["name"] as? String) }.joined(separator: " ")
            }
            return title.isEmpty ? nil : Entry(title: title, artist: artist)
        }
    }

    /// Découpe une ligne CSV (guillemets gérés).
    static func csvFields(_ line: String, _ sep: Character) -> [String] {
        var fields: [String] = []
        var cur = ""
        var quoted = false
        var it = Array(line)
        var i = 0
        while i < it.count {
            let c = it[i]
            if c == "\"" {
                if quoted && i + 1 < it.count && it[i + 1] == "\"" { cur.append("\""); i += 1 } else { quoted.toggle() }
            } else if c == sep && !quoted {
                fields.append(cur.trimmingCharacters(in: .whitespaces)); cur = ""
            } else {
                cur.append(c)
            }
            i += 1
        }
        fields.append(cur.trimmingCharacters(in: .whitespaces))
        it.removeAll()
        return fields
    }
}

/// Retrouve des titres dans le catalogue et fabrique des playlists.
enum PlaylistBuilder {
    /// Associe chaque entrée à un titre du catalogue (3 recherches à la fois). `progress(fait, total)`.
    static func match(_ entries: [TrackListParser.Entry], progress: @escaping @MainActor (Int, Int) -> Void) async -> [Song] {
        let list = Array(entries.prefix(500))
        var results = [Song?](repeating: nil, count: list.count)
        var done = 0
        await withTaskGroup(of: (Int, Song?).self) { g in
            var next = 0
            func add() {
                guard next < list.count else { return }
                let i = next
                next += 1
                g.addTask { (i, await best(for: list[i])) }
            }
            for _ in 0..<3 { add() }
            for await (i, s) in g {
                results[i] = s
                done += 1
                let d = done, total = list.count
                await MainActor.run { progress(d, total) }
                add()
            }
        }
        var seen = Set<String>()
        return results.compactMap { $0 }.filter { seen.insert($0.id).inserted }
    }

    private static func words(_ t: String) -> Set<String> {
        let clean = t.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .replacingOccurrences(of: #"\(.*?\)|\[.*?\]|feat\..*$|ft\..*$"#, with: " ", options: .regularExpression)
        return Set(clean.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count > 1 || $0.allSatisfy(\.isNumber) })
    }

    /// Ressemblance des titres (mots en commun), de 0 à 1.
    private static func similarity(_ a: String, _ b: String) -> Double {
        let wa = words(a), wb = words(b)
        guard !wa.isEmpty, !wb.isEmpty else { return a.lowercased() == b.lowercased() ? 1 : 0 }
        return Double(wa.intersection(wb).count) / Double(min(wa.count, wb.count))
    }

    /// Meilleur titre du catalogue, ou rien si aucun ne correspond vraiment (pas de titre au hasard).
    private static func best(for e: TrackListParser.Entry) async -> Song? {
        guard let r = try? await API.shared.search(e.query) else { return nil }
        let norm: (String) -> String = { $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber } }
        let artist = norm(e.artist)
        var candidates = r.songs
        if let t = r.top?.song { candidates.append(t) }
        candidates += r.videos
        var bestSong: Song?
        var bestScore = 0.0
        for s in candidates {
            // L'ordre « titre - artiste » varie selon les exports : on essaie les deux sens.
            let artistMatches: (String) -> Bool = { a in
                let na = norm(a)
                return !na.isEmpty && s.artists.contains { let n = norm($0.name); return !n.isEmpty && (n.contains(na) || na.contains(n)) }
            }
            // Sens « titre - artiste »
            let forward = similarity(e.title, s.title) + (e.artist.isEmpty || artistMatches(e.artist) ? 0.5 : 0)
            // Sens « artiste - titre » : seulement si l'artiste correspond aussi
            let reverse = e.artist.isEmpty || !artistMatches(e.title) ? 0 : similarity(e.artist, s.title) + 0.5
            let score = max(forward, reverse)
            if score > bestScore { bestScore = score; bestSong = s }
        }
        // Titre et artiste qui correspondent (ou titre identique sans artiste connu).
        return bestScore >= 1.2 || (artist.isEmpty && bestScore >= 1.0) ? bestSong : nil
    }

    /// Playlist « full » d'artistes : leurs titres populaires entremêlés, plus quelques artistes proches.
    static func fromArtists(_ names: [String], perArtist: Int = 30, extras: Int = 4) async -> [Song] {
        var pages: [ArtistPage] = []
        for n in names {
            guard let a = await ArtistResolver.shared.resolve(n), let p = try? await API.shared.artist(a.id, background: true) else { continue }
            pages.append(p)
        }
        guard !pages.isEmpty else { return [] }
        // Titres de chaque artiste (liste complète « Titres » si disponible).
        var lists: [[Song]] = []
        for p in pages {
            var songs = p.songs
            if let bid = p.songsBrowseId, let more = try? await API.shared.playlist(bid), more.songs.count > songs.count { songs = more.songs }
            lists.append(Array(songs.prefix(perArtist)))
        }
        // « etc. » : artistes proches des artistes choisis.
        let chosen = Set(pages.map(\.id))
        var seenA = Set<String>()
        let similar = pages.flatMap { $0.similar.prefix(3) }.filter { !chosen.contains($0.id) && seenA.insert($0.id).inserted }.prefix(extras)
        for s in similar {
            if let p = try? await API.shared.artist(s.id, background: true) { lists.append(Array(p.songs.prefix(5))) }
        }
        // Entremêlés : un titre de chaque artiste à tour de rôle.
        var out: [Song] = []
        var seen = Set<String>()
        let maxLen = lists.map(\.count).max() ?? 0
        for i in 0..<maxLen {
            for l in lists where i < l.count {
                if seen.insert(l[i].id).inserted { out.append(l[i]) }
            }
        }
        return out
    }
}

extension PlaylistBuilder {
    /// Playlist d'ambiance : radios de morceaux de référence + recherches de style + artistes choisis.
    static func vibe(seeds: [String], styles: [String], artists: [String], perArtist: Int = 10, limit: Int = 120) async -> [Song] {
        var lists: [[Song]] = []
        // Radios des morceaux de référence (les titres qui « sonnent pareil »).
        for q in seeds {
            guard let r = try? await API.shared.search(q), let seed = r.songs.first ?? r.top?.song else { continue }
            let radio = (try? await API.shared.radio(seed.id)) ?? []
            lists.append([seed] + radio.filter { $0.id != seed.id })
        }
        // Recherches de style.
        for q in styles {
            if let r = try? await API.shared.search(q) { lists.append(r.songs) }
        }
        // Artistes choisis.
        for n in artists {
            guard let a = await ArtistResolver.shared.resolve(n), let p = try? await API.shared.artist(a.id, background: true) else { continue }
            lists.append(Array(p.songs.prefix(perArtist)))
        }
        var out: [Song] = []
        var seen = Set<String>()
        let maxLen = lists.map(\.count).max() ?? 0
        for i in 0..<maxLen {
            for l in lists where i < l.count {
                if seen.insert(l[i].id).inserted { out.append(l[i]) }
            }
        }
        return Array(out.prefix(limit))
    }
}

/// Playlists préparées pour l'utilisateur (créées une seule fois, en arrière-plan).
@MainActor
enum StarterPlaylists {
    static func ensure() {
        let key = "starter.fullLaguiTheodoraGazoBouss"
        guard !UserDefaults.standard.bool(forKey: key) else { ensureGym(); return }
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000) // après le démarrage, sans le ralentir
            let songs = await PlaylistBuilder.fromArtists(["Lagui", "Theodora", "Gazo", "Bouss"])
            guard songs.count >= 10 else { return }
            Library.shared.create(name: "Full Lagui · Theodora · Gazo · Bouss", songs: songs)
            UserDefaults.standard.set(true, forKey: key)
        }
        ensureGym()
    }

    /// « Salle » : phonk, hood trap, montagem (dans l'esprit d'« Ainsi Bas La Vida »), plus Konieur et La Mano 1.9.
    static func ensureGym() {
        let key = "starter.salle.phonkHoodtrap"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        Task {
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            let songs = await PlaylistBuilder.vibe(
                seeds: ["Ainsi Bas La Vida Hoodtrap Qura", "Ainsi Bas La Vida Funk", "Miss You Hoodtrap Qura"],
                styles: ["hood trap", "brazilian phonk montagem", "phonk gym"],
                artists: ["Konieur", "La Mano 1.9"]
            )
            guard songs.count >= 15 else { return }
            Library.shared.create(name: "Salle · Phonk & Hood trap", songs: songs)
            UserDefaults.standard.set(true, forKey: key)
        }
    }
}
