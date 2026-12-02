import Foundation
import os

/// Client du catalogue (API interne InnerTube de music.youtube.com) et des flux audio.
/// Flux : client « visionOS » qui renvoie des URL audio en clair (méthode documentée par ytm-rs,
/// github.com/grapedjuice/ytm-rs). Repli : manifeste HLS, que AVPlayer lit nativement.
actor API {
    static let shared = API()

    nonisolated private let origin = "https://music.youtube.com"
    nonisolated private let webUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    static let visionUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
    private var version: String
    private var visitor: String
    private var sessionAt: Date
    private var sessionTask: Task<Void, Never>?

    /// Une seule session HTTP/2 réutilisée : connexions TLS gardées ouvertes entre les requêtes.
    /// Travail de fond (accueil, photos d'artistes, préchargements) : connexions séparées,
    /// pour qu'une recherche ou un appui de l'utilisateur ne fasse jamais la queue derrière.
    nonisolated private let bgSession: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15
        c.httpShouldSetCookies = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpMaximumConnectionsPerHost = 3
        return URLSession(configuration: c)
    }()
    private var searchCache: [String: (Date, SearchResults)] = [:]

    nonisolated private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 12
        c.httpShouldSetCookies = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpMaximumConnectionsPerHost = 6
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    enum APIError: LocalizedError {
        case http(Int), unplayable(String), noStream, empty
        var errorDescription: String? {
            switch self {
            case .http(let c): return "Le serveur a répondu \(c)"
            case .unplayable(let r): return r
            case .noStream: return "Aucun flux audio disponible"
            case .empty: return "Réponse vide"
            }
        }
    }

    struct Stream: Codable {
        let url: URL?
        let hls: URL?
        let loudnessDb: Double?
        let expire: Date
    }
    private var streamCache: [String: Stream]
    private var inflight: [String: Task<Stream, Error>] = [:]
    private var radioCache: [String: [Song]] = [:]

    init() {
        let d = UserDefaults.standard
        var v = "", ver = "1.20261124.13.00", at = Date.distantPast
        if let pv = d.string(forKey: "it.visitor"), !pv.isEmpty {
            v = pv
            ver = d.string(forKey: "it.version") ?? ver
            at = Date(timeIntervalSince1970: d.double(forKey: "it.at"))
        }
        visitor = v
        version = ver
        sessionAt = at
        let now = Date().addingTimeInterval(300)
        streamCache = (DiskCache.load([String: Stream].self, "streams") ?? [:]).filter { $0.value.expire > now }
    }

    // MARK: - Session (identifiant visiteur + version du client web)

    /// Appelée au lancement, en tâche de fond : session + connexions préchauffées.
    func warmUp() async {
        await ensureSession()
        // Préchauffe TLS/HTTP2 vers l'hôte des flux (le catalogue est déjà chaud via la session).
        var req = URLRequest(url: URL(string: "https://www.youtube.com/generate_204")!)
        req.setValue(Self.visionUA, forHTTPHeaderField: "User-Agent")
        _ = try? await session.data(for: req)
        if sessionAt > Date().addingTimeInterval(-60) { return }
        var m = URLRequest(url: URL(string: origin + "/generate_204")!)
        m.setValue(webUA, forHTTPHeaderField: "User-Agent")
        _ = try? await session.data(for: m)
    }

    private func ensureSession() async {
        let age = Date().timeIntervalSince(sessionAt)
        if !visitor.isEmpty {
            // Session connue (persistée) : on ne bloque jamais, on la rafraîchit en fond si elle vieillit.
            if age > 12 * 3600 { _ = refreshSession() }
            return
        }
        await refreshSession().value
    }

    private func refreshSession() -> Task<Void, Never> {
        if let t = sessionTask { return t }
        let t = Task { await self.fetchSession() }
        sessionTask = t
        return t
    }

    private func fetchSession() async {
        defer { sessionTask = nil }
        let t0 = Date()
        var req = URLRequest(url: URL(string: origin + "/")!)
        req.setValue(webUA, forHTTPHeaderField: "User-Agent")
        req.setValue("SOCS=CAISAiAD", forHTTPHeaderField: "Cookie")
        req.setValue("fr-FR,fr;q=0.9", forHTTPHeaderField: "Accept-Language")
        guard let res = try? await session.data(for: req), let html = String(data: res.0, encoding: .utf8) else { return }
        if let v = Self.between(html, "\"VISITOR_DATA\":\"", "\"") { visitor = v }
        if let v = Self.between(html, "\"INNERTUBE_CLIENT_VERSION\":\"", "\"") { version = v }
        sessionAt = Date()
        let d = UserDefaults.standard
        d.set(visitor, forKey: "it.visitor")
        d.set(version, forKey: "it.version")
        d.set(sessionAt.timeIntervalSince1970, forKey: "it.at")
        Metrics.log("session InnerTube prête en \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
    }

    private static func between(_ s: String, _ a: String, _ b: String) -> String? {
        guard let r1 = s.range(of: a) else { return nil }
        guard let r2 = s.range(of: b, range: r1.upperBound..<s.endIndex) else { return nil }
        let v = String(s[r1.upperBound..<r2.lowerBound])
        return v.isEmpty ? nil : v
    }

    /// Identifiants de session à jour (seule partie qui touche l'état de l'acteur).
    private func requestContext() async -> (visitor: String, version: String) {
        await ensureSession()
        return (visitor, version)
    }

    private func invalidateSession() { sessionAt = .distantPast }

    /// Requête InnerTube. Hors de l'acteur : réseau et analyse JSON se font en parallèle,
    /// une grosse réponse (accueil) ne bloque jamais la résolution d'un titre ou une recherche.
    nonisolated private func call(_ endpoint: String, _ body: [String: Any], query: String = "", background: Bool = false, auth: Bool = false) async throws -> J {
        let (visitor, version) = await requestContext()
        var payload = body
        var client: [String: Any] = [
            "clientName": "WEB_REMIX",
            "clientVersion": version,
            "hl": "fr",
            "gl": "FR",
            "platform": "DESKTOP",
            "originalUrl": origin,
            "timeZone": TimeZone.current.identifier,
            "utcOffsetMinutes": TimeZone.current.secondsFromGMT() / 60,
        ]
        if !visitor.isEmpty { client["visitorData"] = visitor }
        let context: [String: Any] = ["client": client, "user": ["lockedSafetyMode": false] as [String: Any]]
        payload["context"] = context
        var req = URLRequest(url: URL(string: "\(origin)/youtubei/v1/\(endpoint)?prettyPrint=false\(query)")!)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(webUA, forHTTPHeaderField: "User-Agent")
        req.setValue(origin, forHTTPHeaderField: "Origin")
        req.setValue(origin + "/", forHTTPHeaderField: "Referer")
        req.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue(version, forHTTPHeaderField: "X-YouTube-Client-Version")
        req.setValue("SOCS=CAISAiAD", forHTTPHeaderField: "Cookie")
        if !visitor.isEmpty { req.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        if auth {
            // Compte YouTube connecté : cookies de session + signature SAPISIDHASH.
            guard let a = YTAccount.authHeaders(origin: origin) else { throw APIError.unplayable("Compte YouTube non connecté") }
            for (k, v) in a { req.setValue(v, forHTTPHeaderField: k) }
        }
        let (data, resp) = try await (background ? bgSession : session).data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            if !auth && (code == 400 || code == 403) { await invalidateSession() }
            throw APIError.http(code)
        }
        return J.parse(data)
    }

    // MARK: - Catalogue (chaque page est aussi écrite sur disque)

    nonisolated func home() async throws -> [Shelf] {
        let root = try await call("browse", ["browseId": "FEmusic_home"], background: true)
        var (shelves, cont) = Parser.home(root)
        var pages = 0
        while let c = cont, pages < 2 {
            pages += 1
            guard let more = try? await call("browse", ["continuation": c], background: true) else { break }
            let r = Parser.homeContinuation(more)
            shelves += r.shelves
            cont = r.continuation
        }
        if !shelves.isEmpty { DiskCache.save(shelves, "home") }
        return shelves
    }

    /// Résultats encore frais d'une recherche déjà faite (réaffichage instantané).
    func cachedSearch(_ q: String) -> SearchResults? {
        guard let (d, r) = searchCache[q.lowercased()], Date().timeIntervalSince(d) < 600 else { return nil }
        return r
    }

    private func storeSearch(_ q: String, _ r: SearchResults) {
        searchCache[q.lowercased()] = (Date(), r)
        if searchCache.count > 40, let old = searchCache.min(by: { $0.value.0 < $1.value.0 })?.key { searchCache[old] = nil }
    }

    private var searchInflight: [String: Task<SearchResults, Error>] = [:]

    /// Recherche (même requête en cours partagée : la recherche lancée pendant la frappe
    /// sert directement à l'appui sur « Rechercher », sans seconde requête).
    func search(_ q: String) async throws -> SearchResults {
        let k = q.lowercased()
        if let c = cachedSearch(q) { return c }
        if let t = searchInflight[k] { return try await t.value }
        let t = Task.detached(priority: .userInitiated) { [self] () throws -> SearchResults in
            let t0 = Date()
            let r = Parser.search(try await self.call("search", ["query": q]))
            Metrics.log("réseau recherche « \(q) » : \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
            return r
        }
        searchInflight[k] = t
        defer { searchInflight[k] = nil }
        let r = try await t.value
        storeSearch(q, r)
        return r
    }

    /// Titre à partir de son identifiant vidéo (lien collé) : infos lues dans la file « next ».
    nonisolated func song(_ videoId: String) async throws -> Song {
        let list = try await watchList(playlistId: "RDAMVM" + videoId, videoId: videoId)
        guard let s = list.first(where: { $0.id == videoId }) ?? list.first else { throw APIError.empty }
        return s
    }

    /// Recherche limitée aux artistes (filtre « Artistes » de YouTube Music).
    nonisolated func searchArtists(_ q: String, background: Bool = false) async throws -> [Item] {
        let r = Parser.search(try await call("search", ["query": q, "params": "EgWKAQIgAWoMEA4QChADEAQQCRAF"], background: background))
        var list = r.artists
        if let t = r.top, t.kind == .artist, !list.contains(where: { $0.id == t.id }) { list.insert(t, at: 0) }
        return list
    }

    nonisolated func suggestions(_ q: String) async throws -> (texts: [String], items: [Item]) {
        let root = try await call("music/get_search_suggestions", ["input": q])
        return (Parser.suggestions(root), Parser.suggestionItems(root))
    }

    nonisolated func artist(_ id: String, background: Bool = false) async throws -> ArtistPage {
        let p = Parser.artist(try await call("browse", ["browseId": id], background: background), id: id)
        if !p.name.isEmpty {
            DiskCache.save(p, "artist-" + id)
            Self.pageMemory.withLock { $0["artist-" + id] = p }
        }
        return p
    }

    /// Pages déjà vues pendant la session (lecture mémoire, instantanée, sans disque).
    nonisolated static let pageMemory = OSAllocatedUnfairLock(initialState: [String: Any]())

    /// Lecture mémoire uniquement (sûre à appeler depuis l'init d'une vue).
    nonisolated static func memoryArtist(_ id: String) -> ArtistPage? { pageMemory.withLock { $0["artist-" + id] as? ArtistPage } }

    /// Mémoire puis disque (à appeler hors du fil principal).
    nonisolated static func cachedArtist(_ id: String) async -> ArtistPage? {
        if let m = memoryArtist(id) { return m }
        let p = await Task.detached(priority: .userInitiated) { DiskCache.load(ArtistPage.self, "artist-" + id) }.value
        if let p { pageMemory.withLock { $0["artist-" + id] = p } }
        return p
    }

    nonisolated func album(_ id: String) async throws -> CollectionPage {
        let p = Parser.collection(try await call("browse", ["browseId": id]), id: id, isAlbum: true)
        if !p.songs.isEmpty {
            DiskCache.save(p, "album-" + id)
            Self.pageMemory.withLock { $0["album-" + id] = p }
        }
        return p
    }

    nonisolated func playlist(_ id: String) async throws -> CollectionPage {
        let bid = id.hasPrefix("VL") ? id : "VL" + id
        let p = Parser.collection(try await call("browse", ["browseId": bid]), id: id, isAlbum: false)
        if !p.songs.isEmpty {
            DiskCache.save(p, "playlist-" + id)
            Self.pageMemory.withLock { $0["playlist-" + id] = p }
        }
        return p
    }

    /// Playlist complète (toutes les pages), pour l'import dans « Ma musique ».
    nonisolated func fullPlaylist(_ id: String, limit: Int = 3000, auth: Bool = false) async throws -> CollectionPage {
        let bid = id.hasPrefix("VL") ? id : "VL" + id
        let root = try await call("browse", ["browseId": bid], auth: auth)
        var page = Parser.collection(root, id: id, isAlbum: false)
        guard !page.title.isEmpty || !page.songs.isEmpty else { throw APIError.empty }
        var token = Parser.playlistContinuation(root)
        var seen = Set(page.songs.map(\.id))
        while let t = token, page.songs.count < limit {
            guard let more = try? await call("browse", ["continuation": t], auth: auth) else { break }
            let r = Parser.playlistPage(more)
            let fresh = r.songs.filter { seen.insert($0.id).inserted }
            if fresh.isEmpty && r.next == token { break }
            page.songs += fresh
            token = r.next
        }
        return page
    }

    // MARK: - Compte YouTube (connexion facultative)

    /// Playlists de la bibliothèque du compte connecté (+ « Titres J'aime »).
    nonisolated func accountPlaylists() async throws -> [Item] {
        let root = try await call("browse", ["browseId": "FEmusic_liked_playlists"], auth: true)
        var items: [Item] = []
        for sec in Parser.sectionList(root) {
            items += Parser.items(sec.path("gridRenderer.items").array)
            items += Parser.items(sec.path("musicShelfRenderer.contents").array)
        }
        // On retire la tuile « Nouvelle playlist » et les doublons.
        var seen = Set<String>()
        return items.filter { $0.kind == .playlist && seen.insert($0.id).inserted }
    }

    /// Nom et photo du compte connecté.
    nonisolated func accountInfo() async throws -> (name: String, photo: URL?) {
        let root = try await call("account/account_menu", [:], auth: true)
        let h = root.path("actions.0.openPopupAction.popup.multiPageMenuRenderer.header.activeAccountHeaderRenderer")
        return (h["accountName"].text, Parser.thumb(h["accountPhoto"]))
    }

    /// Extrait l'identifiant d'une playlist depuis un lien YouTube / YouTube Music (ou l'identifiant brut).
    nonisolated static func playlistId(from text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let c = URLComponents(string: t), let list = c.queryItems?.first(where: { $0.name == "list" })?.value, !list.isEmpty {
            return list
        }
        if t.range(of: #"^(VL)?(PL|OLAK5uy_|RD|UU|FL)[A-Za-z0-9_-]{8,}$"#, options: .regularExpression) != nil {
            return t.hasPrefix("VL") ? String(t.dropFirst(2)) : t
        }
        return nil
    }

    nonisolated static func memoryCollection(_ id: String, isAlbum: Bool) -> CollectionPage? {
        pageMemory.withLock { $0[(isAlbum ? "album-" : "playlist-") + id] as? CollectionPage }
    }

    nonisolated static func cachedCollection(_ id: String, isAlbum: Bool) async -> CollectionPage? {
        let key = (isAlbum ? "album-" : "playlist-") + id
        if let m = memoryCollection(id, isAlbum: isAlbum) { return m }
        let p = await Task.detached(priority: .userInitiated) { DiskCache.load(CollectionPage.self, key) }.value
        if let p { pageMemory.withLock { $0[key] = p } }
        return p
    }

    nonisolated func radio(_ videoId: String) async throws -> [Song] {
        try await watchList(playlistId: "RDAMVM" + videoId, videoId: videoId)
    }

    /// File « next » d'une playlist de lecture (radio d'artiste RDEM…, mix RDAMVM…, aléatoire RDAO…).
    private func cachedRadio(_ key: String) -> [Song]? { radioCache[key] }
    private func storeRadio(_ key: String, _ list: [Song]) { radioCache[key] = list }

    nonisolated func watchList(playlistId: String, videoId: String? = nil, background: Bool = false) async throws -> [Song] {
        let key = playlistId + (videoId ?? "")
        if let c = await cachedRadio(key) { return c }
        var body: [String: Any] = [
            "playlistId": playlistId,
            "isAudioOnly": true,
            "tunerSettingValue": "AUTOMIX_SETTING_NORMAL",
            "enablePersistentPlaylistPanel": true,
        ]
        if let v = videoId { body["videoId"] = v }
        let list = Parser.radio(try await call("next", body, background: background))
        if !list.isEmpty { await storeRadio(key, list) }
        return list
    }

    // MARK: - Flux audio

    /// URL déjà résolue et encore valide (lecture instantanée).
    func cachedStream(_ videoId: String) -> Stream? {
        guard let s = streamCache[videoId], s.expire > Date().addingTimeInterval(120) else { return nil }
        return s
    }

    /// Résout le flux d'un titre. Les appels simultanés pour le même titre partagent une seule requête.
    func stream(_ videoId: String, fresh: Bool = false) async throws -> Stream {
        if !fresh, let s = cachedStream(videoId) { return s }
        if !fresh, let t = inflight[videoId] { return try await t.value }
        let t = Task { try await self.fetchStream(videoId) }
        inflight[videoId] = t
        defer { if !fresh { inflight[videoId] = nil } }
        let s = try await t.value
        streamCache[videoId] = s
        persistStreams()
        return s
    }

    private var persistScheduled = false
    private func persistStreams() {
        guard !persistScheduled else { return }
        persistScheduled = true
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let now = Date().addingTimeInterval(300)
            var keep = self.streamCache.filter { $0.value.expire > now }
            if keep.count > 400 { keep = Dictionary(uniqueKeysWithValues: keep.sorted { $0.value.expire > $1.value.expire }.prefix(400).map { ($0.key, $0.value) }) }
            self.streamCache = keep
            DiskCache.save(keep, "streams")
            self.persistScheduled = false
        }
    }

    private func fetchStream(_ videoId: String) async throws -> Stream {
        let ctx = await requestContext()
        do {
            return try await requestStream(videoId, visitor: ctx.visitor)
        } catch APIError.unplayable(let reason) where reason.localizedCaseInsensitiveContains("bot") || reason.localizedCaseInsensitiveContains("sign in") {
            // Contrôle anti-robot : une seconde tentative sans identifiant visiteur passe souvent.
            return try await requestStream(videoId, visitor: nil)
        }
    }

    nonisolated private func requestStream(_ videoId: String, visitor: String?) async throws -> Stream {
        let t0 = Date()
        var client: [String: Any] = [
            "clientName": "VISIONOS",
            "clientVersion": "1.02",
            "deviceMake": "Apple",
            "deviceModel": "RealityDevice17,1",
            "userAgent": Self.visionUA,
            "osName": "visionOS",
            "osVersion": "26.5.23O471",
            "hl": "en",
            "gl": "US",
        ]
        if let visitor { client["visitorData"] = visitor }
        let body: [String: Any] = ["context": ["client": client], "videoId": videoId, "contentCheckOk": true, "racyCheckOk": true]
        var req = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.visionUA, forHTTPHeaderField: "User-Agent")
        req.setValue("101", forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue("1.02", forHTTPHeaderField: "X-YouTube-Client-Version")
        req.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        if let visitor, !visitor.isEmpty { req.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw APIError.http(code) }
        let j = J.parse(data)
        let status = j.path("playabilityStatus.status").string ?? "UNPLAYABLE"
        guard status == "OK" else {
            let reason = j.path("playabilityStatus.reason").string ?? "Titre indisponible"
            Metrics.log("flux \(videoId) refusé (\(status)) : \(reason)")
            throw APIError.unplayable(reason)
        }
        // AVPlayer : AAC dans MP4 (itag 140, sinon 139). L'Opus/WebM n'est pas lu par iOS.
        let formats = j.path("streamingData.adaptiveFormats").array
        let pick = [140, 139].compactMap { tag in formats.first { $0["itag"].int == tag && $0["url"].string != nil } }.first
        let url = pick?["url"].string.flatMap(URL.init(string:))
        let hls = j.path("streamingData.hlsManifestUrl").string.flatMap(URL.init(string:))
        guard url != nil || hls != nil else { throw APIError.noStream }
        var loud = pick?["loudnessDb"].double
        if loud == nil, let p = j.path("playerConfig.audioConfig.perceptualLoudnessDb").double {
            loud = p - (j.path("playerConfig.audioConfig.loudnessTargetLkfs").double ?? -14)
        }
        var expire = Date().addingTimeInterval(5 * 3600)
        if let u = url, let e = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "expire" })?.value, let t = Double(e) {
            expire = Date(timeIntervalSince1970: t)
        }
        Metrics.log("flux \(videoId) résolu en \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        return Stream(url: url, hls: hls, loudnessDb: loud, expire: expire)
    }
}

/// Préchargement des URL de flux : priorité aux titres suivants de la file, puis aux titres visibles.
actor Prefetcher {
    static let shared = Prefetcher()
    private var urgent: [String] = []
    private var visible: [String] = []
    private var running = 0
    private var done = Set<String>()
    private let maxConcurrent = 3

    /// Titres suivants de la file (priorité haute).
    func upcoming(_ ids: [String]) {
        // Radios en direct : rien à préparer côté YouTube.
        for id in ids.reversed() where !done.contains(id) && !id.hasPrefix("live:") {
            urgent.removeAll { $0 == id }
            urgent.insert(id, at: 0)
        }
        pump()
    }

    /// Titre visible à l'écran (priorité basse, file limitée aux plus récents).
    func visible(_ id: String) {
        guard !id.hasPrefix("live:"), !done.contains(id), !visible.contains(id), !urgent.contains(id) else { return }
        visible.append(id)
        if visible.count > 12 { visible.removeFirst(visible.count - 12) }
        pump()
    }

    private var runningVisible = 0
    private var pausedUntil = Date.distantPast

    private func pump() {
        while running < maxConcurrent {
            let id: String
            let isVisible: Bool
            if !urgent.isEmpty {
                id = urgent.removeFirst(); isVisible = false
            } else if !visible.isEmpty, runningVisible == 0, Date() > pausedUntil {
                // titres visibles : un seul à la fois, et jamais pendant une pause anti-robot
                id = visible.removeLast(); isVisible = true
            } else { return }
            guard !done.contains(id) else { continue }
            done.insert(id)
            running += 1
            if isVisible { runningVisible += 1 }
            Task {
                var refused = false
                do { _ = try await API.shared.stream(id) } catch { refused = true }
                // Titres prioritaires seulement (suivants de la file) : on lit aussi l'en-tête audio.
                // Jamais pour les titres simplement visibles : trop de chargements saturent la lecture.
                if !refused && !isVisible { await Player.shared.prewarm(id) }
                self.finished(isVisible, refused: refused)
            }
        }
    }

    private func finished(_ isVisible: Bool, refused: Bool) {
        running -= 1
        if isVisible { runningVisible -= 1 }
        if refused {
            // Refus du serveur : on lève le pied 2 minutes sur le préchargement opportuniste.
            pausedUntil = Date().addingTimeInterval(120)
            visible.removeAll()
        }
        pump()
    }

    /// Un flux expiré peut être redemandé.
    func forget(_ id: String) { done.remove(id) }
}
