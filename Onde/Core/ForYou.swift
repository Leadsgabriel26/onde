import SwiftUI

/// Un mix construit autour d'un artiste (radio d'artiste InnerTube RDEM…, sinon RDAMVM d'un de ses titres).
struct Mix: Identifiable, Codable, Hashable {
    var id: String            // playlistId
    var artistId: String
    var title: String
    var subtitle: String
    var thumb: URL?
    var covers: [URL]
    var seed: [Song]          // titres populaires : démarrage instantané
}

struct ForYouFeed: Codable {
    var forArtists: [String] = []
    var mixes: [Mix] = []
    var quick: [Song] = []
    var releases: [Item] = []
    var similar: [Item] = []
    var catalog: [Shelf] = []
}

/// Accueil « Pour toi » : affiché instantanément depuis le disque, puis reconstruit en silence.
@MainActor
final class HomeStore: ObservableObject {
    static let shared = HomeStore()
    @Published private(set) var feed: ForYouFeed
    @Published private(set) var refreshing = false
    @Published private(set) var error: String?
    private var task: Task<Void, Never>?

    private init() {
        feed = DiskCache.load(ForYouFeed.self, "foryou") ?? ForYouFeed()
        if feed.catalog.isEmpty, let shelves = DiskCache.load([Shelf].self, "home") { feed.catalog = shelves }
    }

    var isEmpty: Bool { feed.mixes.isEmpty && feed.catalog.isEmpty && feed.quick.isEmpty }

    /// Rafraîchit si besoin (contenu vieux de plus de 10 min ou goûts modifiés).
    func refreshIfNeeded() {
        let ids = Taste.shared.profile.artists.map(\.id)
        let stale = (DiskCache.age("foryou") ?? .infinity) > 600
        if stale || ids != feed.forArtists || isEmpty { refresh() }
        warm()
    }

    func refresh() {
        task?.cancel()
        refreshing = true
        task = Task { await build() }
    }

    func awaitRefresh() async {
        refresh()
        await task?.value
    }

    private func build() async {
        let t0 = Date()
        let artists = Array(Taste.shared.profile.artists.prefix(8))
        async let catalogTask = try? API.shared.home()
        // Pages des artistes choisis, en parallèle.
        let pages: [ArtistPage] = await withTaskGroup(of: (Int, ArtistPage?).self) { g in
            for (i, a) in artists.enumerated() {
                g.addTask { (i, try? await API.shared.artist(a.id, background: true)) }
            }
            var out: [(Int, ArtistPage)] = []
            for await (i, p) in g { if let p { out.append((i, p)) } }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
        let catalog = await catalogTask ?? []
        if Task.isCancelled { return }

        var f = ForYouFeed()
        f.forArtists = Taste.shared.profile.artists.map(\.id)
        f.catalog = catalog.isEmpty ? feed.catalog : catalog
        let chosen = Set(f.forArtists)

        for p in pages {
            let seed = Array(p.songs.prefix(5))
            guard let pid = p.radioId ?? seed.first.map({ "RDAMVM" + $0.id }) else { continue }
            let similarNames = p.similar.prefix(3).map(\.title)
            f.mixes.append(Mix(
                id: pid,
                artistId: p.id,
                title: p.name,
                subtitle: ([p.name] + similarNames).joined(separator: ", "),
                thumb: p.thumb,
                covers: Array(seed.compactMap(\.thumb).prefix(3)),
                seed: seed
            ))
        }

        // Écoute rapide : titres populaires de chaque artiste, entremêlés (ordre stable sur la journée).
        var rng = SeededRandom(seed: UInt64(Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 1))
        let lists = pages.map { Array($0.songs.prefix(5)).shuffled(using: &rng) }
        var quick: [Song] = []
        for i in 0..<5 { for l in lists where i < l.count { quick.append(l[i]) } }
        var seenSongs = Set<String>()
        f.quick = Array(quick.filter { seenSongs.insert($0.id).inserted }.prefix(20))

        // Nouveautés : albums et singles des artistes choisis, les plus récents d'abord.
        var seen = Set<String>()
        f.releases = pages.flatMap { p in p.releases.prefix(4).map { r -> Item in
            var r = r
            let kind = r.subtitle.hasPrefix("Single") ? "Single" : r.subtitle.hasPrefix("EP") ? "EP" : "Album"
            r.subtitle = [p.name, kind, r.year > 0 ? String(r.year) : nil].compactMap { $0 }.joined(separator: " · ")
            return r
        } }
        .filter { seen.insert($0.id).inserted }
        .sorted { $0.year > $1.year }
        f.releases = Array(f.releases.prefix(16))

        // Artistes similaires (hors artistes déjà choisis).
        var seenA = Set<String>()
        let sim = pages.flatMap { Array($0.similar.prefix(6)) }.filter { !chosen.contains($0.id) && seenA.insert($0.id).inserted }
        f.similar = Array(sim.shuffled(using: &rng).prefix(14))

        if f.mixes.isEmpty && f.catalog.isEmpty {
            error = "Pas de connexion"
            refreshing = false
            return
        }
        withAnimation(Theme.spring) { feed = f }
        error = nil
        refreshing = false
        DiskCache.save(f, "foryou")
        Metrics.log("Pour toi reconstruit en \(Int(Date().timeIntervalSince(t0) * 1000)) ms (\(f.mixes.count) mix, \(f.catalog.count) étagères)")
        warm()
    }

    /// Prépare le terrain pour un démarrage instantané : flux des premiers titres, listes des mix, images.
    private func warm() {
        let feed = self.feed
        Task {
            var ids: [String] = []
            ids += feed.mixes.prefix(2).compactMap { $0.seed.first?.id }
            ids += feed.quick.prefix(2).map(\.id)
            await Prefetcher.shared.upcoming(ids)
            for m in feed.mixes.prefix(2) { _ = try? await API.shared.watchList(playlistId: m.id, background: true) }
        }
        ImagePipeline.shared.prefetch(feed.mixes.prefix(6).compactMap(\.thumb), px: 800)
        ImagePipeline.shared.prefetch(feed.quick.prefix(12).compactMap(\.thumb), px: 150)
        ImagePipeline.shared.prefetch(feed.releases.prefix(6).compactMap(\.thumb), px: 450)
        for s in feed.catalog.prefix(3) {
            ImagePipeline.shared.prefetch(s.items.prefix(5).compactMap(\.thumb), px: 450)
        }
    }
}

/// Générateur pseudo-aléatoire déterministe (ordre stable dans la journée).
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
