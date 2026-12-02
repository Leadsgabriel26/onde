#if DEBUG
import SwiftUI
import AVFoundation

/// Pilote de test (DEBUG uniquement) : scénario passé par la variable d'environnement ONDE_SCRIPT.
/// Exemple : SIMCTL_CHILD_ONDE_SCRIPT="taste:Ninho,Gazo;wait:4;playsearch:Ninho:0;wait:6;open;lyrics"
/// Détecteur de blocages du fil principal (DEBUG) : signale toute attente > 80 ms.
final class HangDetector: @unchecked Sendable {
    static let shared = HangDetector()
    private let q = DispatchQueue(label: "onde.hang", qos: .userInteractive)
    var label = "?"
    func start() {
        q.async { self.tick() }
    }
    private func tick() {
        let sent = DispatchTime.now()
        let sem = DispatchSemaphore(value: 0)
        DispatchQueue.main.async { sem.signal() }
        sem.wait()
        let ms = Double(DispatchTime.now().uptimeNanoseconds - sent.uptimeNanoseconds) / 1_000_000
        if ms > 80 { Metrics.log("⚠️ fil principal bloqué \(Int(ms)) ms (pendant : \(label))") }
        q.asyncAfter(deadline: .now() + 0.03) { self.tick() }
    }
}

@MainActor
enum Autotest {
    static var keep: AnyObject?
    static func startIfRequested() {
        let env = ProcessInfo.processInfo.environment
        if env["ONDE_HANGS"] == "1" { HangDetector.shared.start() }
        if env["ONDE_RESET"] == "1" {
            Taste.shared.reset()
            for k in ["foryou", "home", "player-session", "streams"] { DiskCache.remove(k) }
        }
        guard let script = env["ONDE_SCRIPT"], !script.isEmpty else { return }
        Library.shared.recordsPlays = false
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            for raw in script.split(separator: ";") {
                await run(String(raw).trimmingCharacters(in: .whitespaces))
            }
            Metrics.log("autotest terminé")
        }
    }

    private static func run(_ cmd: String) async {
        let parts = cmd.split(separator: ":", maxSplits: 2).map(String.init)
        let p = Player.shared, r = Router.shared
        Metrics.log("▶︎ \(cmd)")
        HangDetector.shared.label = cmd
        switch parts.first ?? "" {
        case "wait":
            let s = Double(parts.count > 1 ? parts[1] : "1") ?? 1
            try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
        case "taste":
            let names = parts.count > 1 ? parts[1].split(separator: ",").map(String.init) : []
            var items: [Item] = []
            for n in names { if let a = await ArtistResolver.shared.resolve(n) { items.append(a) } }
            Taste.shared.save(genres: ["rapfr"], artists: items)
            HomeStore.shared.refresh()
        case "search":
            r.tab = .search
            r.searchRequest = parts.count > 1 ? parts[1] : "Ninho"
        case "playsearch":
            let q = parts.count > 1 ? parts[1] : "Ninho"
            let i = Int(parts.count > 2 ? parts[2] : "0") ?? 0
            if let res = try? await API.shared.search(q), !res.songs.isEmpty {
                p.play(res.songs, at: min(i, res.songs.count - 1))
            } else {
                Metrics.log("recherche « \(q) » vide")
            }
        case "playquick":
            let i = Int(parts.count > 1 ? parts[1] : "0") ?? 0
            let q = HomeStore.shared.feed.quick
            if !q.isEmpty { p.play(q, at: min(i, q.count - 1)) }
        case "playmix":
            if let m = HomeStore.shared.feed.mixes.first { p.playMix(playlistId: m.id, fallback: m.seed) }
        case "open": r.expandPlayer()
        case "close": r.collapsePlayer()
        case "lyrics": withAnimation(Theme.hero) { r.panel = .lyrics }
        case "queue": withAnimation(Theme.hero) { r.panel = .queue }
        case "artwork": withAnimation(Theme.hero) { r.panel = .artwork }
        case "pause": p.pause()
        case "play": p.play()
        case "next": p.next()
        case "seekend":
            let back = Double(parts.count > 1 ? parts[1] : "5") ?? 5
            p.seek(to: max(0, p.clock.duration - back))
        case "seek":
            p.seek(to: Double(parts.count > 1 ? parts[1] : "0") ?? 0)
        case "tab":
            let t = parts.count > 1 ? parts[1] : "home"
            r.tab = t == "search" ? .search : t == "library" ? .library : t == "radio" ? .radio : .home
        case "artist":
            if let a = await ArtistResolver.shared.resolve(parts.count > 1 ? parts[1] : "Ninho") { r.go(.artist(a.id)) }
        case "album":
            if let res = try? await API.shared.search(parts.count > 1 ? parts[1] : "Ninho") {
                if let t = res.top, t.kind == .album { r.go(.album(t.id)) } else if let a = res.albums.first { r.go(.album(a.id)) }
            }
        case "like":
            if let c = p.current { Library.shared.toggleLike(c) }
        case "newplaylist":
            let name = parts.count > 1 ? parts[1] : "Test"
            Library.shared.create(name: name, songs: Array(p.queue.prefix(8)))
        case "import":
            let link = parts.count > 1 ? parts.dropFirst().joined(separator: ":") : ""
            if let id = API.playlistId(from: link), let page = try? await API.shared.fullPlaylist(id) {
                Library.shared.create(name: page.title, songs: page.songs, sourceId: id)
                Metrics.log("import « \(page.title) » : \(page.songs.count) titres")
            } else { Metrics.log("import échoué : \(link)") }
        case "settings": r.showSettings = true
        case "type":
            // simule une saisie/coller dans le champ de recherche
            r.tab = .search
            r.searchRequest = parts.count > 1 ? parts.dropFirst().joined(separator: ":") : ""
        case "liked": r.go(.liked)
        case "download":
            if let res = try? await API.shared.search(parts.count > 1 ? parts[1] : "bouss hypnotisé"), let s = res.songs.first {
                Downloads.shared.download([s])
            }
        case "playdl":
            let l = Downloads.shared.songs
            Metrics.log("téléchargés : \(l.count) — fichier local : \(l.first.flatMap { Downloads.localFile($0.id)?.lastPathComponent } ?? "-")")
            if !l.isEmpty { p.play(l) }
        case "vol":
            Metrics.log("volume lecteur : \(String(format: "%.2f", p.debugVolume)) · pos \(Int(p.clock.position))/\(Int(p.clock.duration)) · \(p.current?.title ?? "") · \(p.debugTail)")
        case "genre": r.go(.genre(parts.count > 1 ? parts[1] : "rapfr"))
        case "focus":
            r.tab = .search
            r.searchTyping = ""
        case "libsec":
            if let sec = LibrarySection(rawValue: parts.count > 1 ? parts[1] : "artists") { r.go(.library(sec)) }
        case "compact": r.setCompact(true)
        case "rawswitch":
            // Test brut : AVPlayer neuf, indépendant du lecteur de l'app.
            let ids = parts.count > 1 ? parts[1].split(separator: ",").map(String.init) : []
            guard ids.count == 2, let a = try? await API.shared.stream(ids[0]), let b = try? await API.shared.stream(ids[1]),
                  let ua = a.url, let ub = b.url else { Metrics.log("rawswitch : flux introuvables"); break }
            let opts: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": API.visionUA]]
            let raw = AVPlayer()
            Autotest.keep = raw
            var t0 = Date()
            raw.replaceCurrentItem(with: AVPlayerItem(asset: AVURLAsset(url: ua, options: opts)))
            raw.playImmediately(atRate: 1)
            for _ in 0..<100 { if raw.timeControlStatus == .playing { break }; try? await Task.sleep(nanoseconds: 50_000_000) }
            Metrics.log("rawswitch A joue après \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            t0 = Date()
            raw.replaceCurrentItem(with: AVPlayerItem(asset: AVURLAsset(url: ub, options: opts)))
            raw.playImmediately(atRate: 1)
            var ok = false
            for _ in 0..<300 { if raw.timeControlStatus == .playing && raw.currentTime().seconds > 0.05 { ok = true; break }; try? await Task.sleep(nanoseconds: 50_000_000) }
            Metrics.log("rawswitch B \(ok ? "joue" : "BLOQUÉ") après \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
            raw.pause()
        case "playvideo":
            // Radio lancée depuis un clip (miniatures i.ytimg.com 16:9).
            let id = parts.count > 1 ? parts[1] : "dQw4w9WgXcQ"
            p.startRadio(from: Song(id: id, title: "Clip", artists: [], album: nil, albumId: nil, duration: 213,
                                    thumb: URL(string: "https://i.ytimg.com/vi/\(id)/hq720.jpg?sqp=-oaymwEKCNUGEN8DIABIWg&rs=x")))
        case "lockart":
            if #available(iOS 26.0, *), let s = p.current, let u = s.thumb,
               let img = await ImagePipeline.shared.image(u, px: 1080) {
                Metrics.log("lockart supporté=\(LockArtwork.supported) image=\(Int(img.size.width))")
                LockArtwork.shared.debugRender(songId: s.id, image: img, size: CGSize(width: 1206, height: 1608))
            }
        case "scrolly":
            NotificationCenter.default.post(name: .init("onde.debugScroll"), object: Double(parts.count > 1 ? parts[1] : "100") ?? 100)
        case "automix":
            UserDefaults.standard.set(parts.count < 2 || parts[1] != "off", forKey: Player.automixKey)
            if parts.count > 2, let sec = Double(parts[2]) { UserDefaults.standard.set(sec, forKey: Player.automixSecondsKey) }
            Metrics.log("AutoMix réglé : \(UserDefaults.standard.bool(forKey: Player.automixKey))")
        case "live":
            // live:<id> : lance une radio en direct (file = toutes les radios).
            if let st = LiveRadio.station(parts.count > 1 ? parts[1] : "nrj") { LiveLauncher.play(st, in: LiveRadio.all) }
        case "radioartist":
            if let a = HomeStore.shared.feed.similar.first { RadioStations.playArtist(id: a.id) }
        case "playids":
            // Titres téléchargés, dans l'ordre donné (tests AutoMix calé).
            let ids = parts.count > 1 ? parts[1].split(separator: ",").map(String.init) : []
            let songs = ids.compactMap { id in Downloads.shared.songs.first { $0.id == id } }
            if !songs.isEmpty { p.play(songs) }
        case "rawplay":
            let id = parts.count > 1 ? parts[1] : "RGNHNGVLsG8"
            guard let st = try? await API.shared.stream(id), let u = st.url else { Metrics.log("rawplay : pas de flux"); break }
            let raw = AVPlayer(playerItem: AVPlayerItem(asset: AVURLAsset(url: u, options: ["AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": API.visionUA]])))
            Autotest.keep = raw
            raw.play()
            for i in 1...4 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                Metrics.log("rawplay t+\(i)s : temps=\(String(format: "%.2f", raw.currentTime().seconds)) statut=\(raw.currentItem?.status.rawValue ?? -1) tcs=\(raw.timeControlStatus.rawValue)")
            }
            raw.pause()
        case "typing":
            r.tab = .search
            let full = parts.count > 1 ? parts[1] : "gazo"
            // frappe lettre par lettre (120 ms entre chaque)
            for i in 1...full.count {
                r.searchTyping = String(full.prefix(i))
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        case "submitsearch":
            let q = parts.count > 1 ? parts[1] : "gazo"
            let t0 = Date()
            _ = try? await API.shared.search(q)
            Metrics.log("recherche « \(q) » prête en \(Int(Date().timeIntervalSince(t0) * 1000)) ms (après frappe)")
            r.searchRequest = q
        case "soundiiz":
            let csv = """
            "title","artist","album","isrc"
            "La donneuse","Lagui","",""
            "PROBATION","Gazo","",""
            "Kongolese sous BBL","Theodora","",""
            "Bentley","Bouss","",""
            "Titre qui n'existe pas du tout zzqx","Personne","",""
            """
            let entries = TrackListParser.parse(csv)
            let songs = await PlaylistBuilder.match(entries) { _, _ in }
            Metrics.log("soundiiz : \(entries.count) lignes lues, \(songs.count) titres trouvés : \(songs.map { $0.title + " – " + $0.artistLine }.joined(separator: " | "))")
            Library.shared.create(name: "Test Soundiiz", songs: songs)
        case "back":
            if r.tab == .home, !r.homePath.isEmpty { r.homePath.removeLast() }
            if r.tab == .search, !r.searchPath.isEmpty { r.searchPath.removeLast() }
        case "scroll":
            Router.shared.scrollTarget = parts.count > 1 ? parts[1] : "mixes"
            try? await Task.sleep(nanoseconds: 50_000_000)
            Router.shared.scrollTarget = nil
        case "artistall", "artistmix":
            let q = parts.count > 1 ? parts[1] : "bouss"
            if let res = try? await API.shared.search(q), let a = res.top, a.kind == .artist {
                let known = res.songs.filter { $0.artists.contains { $0.id == a.id || $0.name == a.title } }
                if parts[0] == "artistall" { ArtistPlayback.playAll(a, page: nil, known: known) } else { ArtistPlayback.mix(a, page: nil, known: known) }
            } else { Metrics.log("pas d'artiste en tête pour « \(q) »") }
        case "playnext":
            // insère un autre titre juste après le titre en cours (file modifiée)
            if let res = try? await API.shared.search(parts.count > 1 ? parts[1] : "gazo"), let s = res.songs.first { p.playNext(s) }
        case "dur":
            let id = parts.count > 1 ? parts[1] : "nL-JSiy-_dE"
            guard let st = try? await API.shared.stream(id), let u = st.url else { Metrics.log("dur : pas de flux"); break }
            let plain = AVURLAsset(url: u, options: ["AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": API.visionUA]])
            let d1 = (try? await plain.load(.duration))?.seconds ?? -1
            var d2 = -1.0
            if let custom = StreamResource.asset(for: u) { d2 = (try? await custom.load(.duration))?.seconds ?? -1 }
            let it = AVPlayerItem(asset: plain)
            let raw = AVPlayer(playerItem: it)
            Autotest.keep = raw
            for _ in 0..<60 { if it.status == .readyToPlay { break }; try? await Task.sleep(nanoseconds: 100_000_000) }
            let d3 = it.duration.seconds
            var d4 = -1.0
            if let custom = StreamResource.asset(for: u) {
                let it2 = AVPlayerItem(asset: custom)
                let raw2 = AVPlayer(playerItem: it2)
                for _ in 0..<60 { if it2.status == .readyToPlay { break }; try? await Task.sleep(nanoseconds: 100_000_000) }
                d4 = it2.duration.seconds
                _ = raw2
            }
            Metrics.log("dur \(id) : asset direct \(d1) s, asset chargeur \(d2) s, item direct \(d3) s, item chargeur \(d4) s, serveur \(StreamResource.serverDuration(of: u) ?? -1)")
        case "state":
            Metrics.log("état : \(p.current?.title ?? "-") [\(p.current?.id ?? "-")] · son = \(p.debugAudioId ?? "-") · lecture=\(p.isPlaying) · tampon=\(p.isBuffering) · pos=\(Int(p.clock.position))/\(Int(p.clock.duration)) · file=\(p.queue.count) · répétition=\(p.repeatMode) · automix=\(UserDefaults.standard.object(forKey: Player.automixKey) as? Bool ?? true) · erreur=\(p.errorMessage ?? "-")")
        default:
            Metrics.log("commande inconnue : \(cmd)")
        }
    }
}
#endif
