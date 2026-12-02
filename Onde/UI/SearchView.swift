import SwiftUI

/// Recherche : barre de recherche native d'iOS (comme Apple Music) — clavier, copier-coller,
/// sélection et bouton Annuler gérés par le système. Les suggestions s'affichent par-dessus la page
/// pendant la frappe ; la page elle-même ne se redessine pas à chaque lettre.
struct SearchView: View {
    private var router: Router { Router.shared }
    @State private var text = ""
    @State private var searching = false
    @State private var showSuggestions = false
    @State private var query = ""
    @State private var suggestions: [String] = []
    @State private var liveItems: [Item] = []
    @State private var liveQuery = ""
    /// Résultats provisoires (tirés des suggestions) affichés en attendant la recherche complète.
    @State private var provisional = false
    @State private var typedAt: Date?
    @State private var primeTask: Task<Void, Never>?
    @State private var results: SearchResults?
    @State private var loading = false
    @State private var error: String?
    @State private var suggestTask: Task<Void, Never>?
    @State private var searchTask: Task<Void, Never>?
    /// Texte placé par l'app (suggestion touchée, recherche relancée) : ne relance pas de suggestions.
    @State private var settingText = false
    /// « Catalogue » (YouTube Music) ou « Ma musique » (titres enregistrés), comme Apple Music / Bibliothèque.
    @State private var scope: SearchScope = .catalog
    enum SearchScope: Hashable { case catalog, library }
    @AppStorage("recentSearches") private var recentRaw = ""

    private var recents: [String] { recentRaw.split(separator: "\n").map(String.init) }

    var body: some View {
        ScrollView {
            SearchPage(results: results, query: query, loading: loading, provisional: provisional, error: error,
                       recentRaw: recentRaw, onSearch: { submit($0) }, onClearRecents: { recentRaw = "" })
                .equatable()
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.background)
            .navigationTitle("Rechercher")
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $text, isPresented: $searching,
                        placement: UI.native ? .automatic : .navigationBarDrawer(displayMode: .always),
                        prompt: Text("Artistes, titres, albums, liens…"))
            .searchScopes($scope, activation: .onSearchPresentation) {
                Text("Catalogue").tag(SearchScope.catalog)
                Text("Bibliothèque").tag(SearchScope.library)
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .searchSuggestions { suggestionRows }
            .onChange(of: scope) { _, sc in
                if sc == .library {
                    searchTask?.cancel()
                    localSearch(text)
                } else if !text.trimmingCharacters(in: .whitespaces).isEmpty {
                    submit(text)
                } else {
                    results = nil
                }
            }
            .onSubmit(of: .search) { submit(text) }
            .onChange(of: text) { _, v in
                if settingText { settingText = false; return }
                // Champ vidé (croix) : retour aux récentes et aux styles.
                if v.isEmpty, results != nil || loading { clear(); showSuggestions = searching; return }
                if scope == .library { localSearch(v); return }
                suggest(v)
            }
            .onChange(of: searching) { _, on in
                // Champ touché : recherches récentes ; « Annuler » : retour à l'accueil de la recherche.
                if on { if results == nil { showSuggestions = true } } else { clear() }
            }
            .onReceive(Router.shared.$searchRequest) { q in
                if let q { submit(q); DispatchQueue.main.async { Router.shared.searchRequest = nil } }
            }
            .onReceive(Router.shared.$searchTyping) { t in
                guard let t else { return }
                searching = true
                text = t
            }
    }

    // MARK: Suggestions (par-dessus la page, pendant la frappe)

    @ViewBuilder
    private var suggestionRows: some View {
        if showSuggestions {
            if text.trimmingCharacters(in: .whitespaces).isEmpty {
                if !recents.isEmpty {
                    Section {
                        ForEach(recents.prefix(10), id: \.self) { r in
                            Button { submit(r) } label: {
                                Label(r, systemImage: "magnifyingglass").foregroundStyle(Theme.text)
                            }
                        }
                    } header: {
                        HStack {
                            Text("Recherches récentes")
                            Spacer()
                            Button("Effacer") { recentRaw = "" }.foregroundStyle(Theme.brand)
                        }
                    }
                }
            } else {
                ForEach(suggestions.prefix(liveItems.isEmpty ? 8 : 4), id: \.self) { s in
                    Button { submit(s) } label: {
                        Label(s, systemImage: "magnifyingglass").foregroundStyle(Theme.text)
                    }
                }
                ForEach(liveItems.prefix(5)) { it in
                    Button { openLive(it) } label: { LiveRow(item: it) }
                }
            }
        }
    }

    private func openLive(_ it: Item) {
        showSuggestions = false
        router.dismissKeyboard()
        if let s = it.song {
            Player.shared.startRadio(from: s)
        } else if let r = it.route {
            router.go(r)
        }
    }

    private func suggest(_ v: String) {
        suggestTask?.cancel()
        primeTask?.cancel()
        let q = v.trimmingCharacters(in: .whitespacesAndNewlines)
        showSuggestions = true
        // Lien collé : on l'ouvre directement, sans attendre « Rechercher ».
        if YouTubeLink.parse(q) != nil { submit(q); return }
        guard q.count > 1 else {
            if !suggestions.isEmpty { suggestions = [] }
            if !liveItems.isEmpty { liveItems = [] }
            return
        }
        if typedAt == nil { typedAt = Date() }
        suggestTask = Task {
            try? await Task.sleep(nanoseconds: 90_000_000)
            if Task.isCancelled { return }
            guard let r = try? await API.shared.suggestions(q), !Task.isCancelled else { return }
            if r.texts != suggestions { suggestions = r.texts }
            if r.items.map(\.id) != liveItems.map(\.id) { liveItems = r.items }
            liveQuery = q
            if let t = typedAt {
                Metrics.log("frappe → suggestions « \(q) » : \(Int(Date().timeIntervalSince(t) * 1000)) ms")
                typedAt = nil
            }
            // Flux du premier titre proposé préparé, pour un démarrage immédiat si on le touche.
            if let it = r.items.first(where: { $0.song != nil }) { await Prefetcher.shared.visible(it.id) }
        }
        // Pause dans la frappe : la recherche complète part en avance (prête à l'appui sur « Rechercher »).
        primeTask = Task {
            try? await Task.sleep(nanoseconds: 280_000_000)
            if Task.isCancelled { return }
            _ = try? await API.shared.search(q)
        }
    }

    private func clear() {
        suggestTask?.cancel()
        primeTask?.cancel()
        searchTask?.cancel()
        liveItems = []
        suggestions = []
        results = nil
        query = ""
        loading = false
        provisional = false
        error = nil
        showSuggestions = false
    }

    private func submit(_ q: String) {
        let t = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        suggestTask?.cancel()
        showSuggestions = false
        router.dismissKeyboard()
        let live = liveQuery.lowercased() == t.lowercased() ? liveItems : []
        if let link = YouTubeLink.parse(t) {
            settingText = text != ""
            text = ""
            open(link)
            return
        }
        if text != t { settingText = true; text = t }
        if scope == .library { localSearch(t); return }
        query = t
        var r = recents.filter { $0.lowercased() != t.lowercased() }
        r.insert(t, at: 0)
        recentRaw = r.prefix(10).joined(separator: "\n")
        error = nil
        searchTask?.cancel()
        let t0 = Date()
        searchTask = Task {
            // Recherche déjà faite (ou lancée pendant la frappe) : affichage immédiat.
            if let cached = await API.shared.cachedSearch(t) {
                results = cached
                provisional = false
                loading = false
                Metrics.log("recherche « \(t) » affichée en \(Int(Date().timeIntervalSince(t0) * 1000)) ms (déjà prête)")
                return
            }
            // Résultats directs déjà reçus pendant la frappe affichés tout de suite ;
            // la liste complète les remplace dès qu'elle arrive.
            if !live.isEmpty {
                results = Self.provisionalResults(live)
                provisional = true
            } else {
                results = nil
            }
            loading = true
            do {
                let res = try await API.shared.search(t)
                if Task.isCancelled { return }
                results = res
                provisional = false
                loading = false
                Metrics.log("recherche « \(t) » affichée en \(Int(Date().timeIntervalSince(t0) * 1000)) ms\(live.isEmpty ? "" : " (provisoire tout de suite)")")
                await Prefetcher.shared.upcoming(Array(res.songs.prefix(1).map(\.id)))
                ImagePipeline.shared.prefetch(res.ordered.prefix(12).compactMap(\.thumb), px: 150)
            } catch {
                if Task.isCancelled { return }
                if !provisional { self.error = error.localizedDescription }
                provisional = false
                loading = false
            }
        }
    }

    /// Recherche instantanée dans Ma musique (titres aimés, playlists, écoutes récentes).
    private func localSearch(_ q: String) {
        let lib = Library.shared
        let fold: (String) -> String = { $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current) }
        let k = fold(q.trimmingCharacters(in: .whitespaces))
        showSuggestions = false
        loading = false
        provisional = false
        error = nil
        guard !k.isEmpty else { results = nil; query = ""; return }
        let m: (String) -> Bool = { fold($0).contains(k) }
        var seen = Set<String>()
        var r = SearchResults()
        r.songs = (lib.allSongs + lib.history).filter { (m($0.title) || m($0.artistLine)) && seen.insert($0.id).inserted }.prefix(60).map { $0 }
        r.artists = lib.artists.filter { m($0.name) }.compactMap { a in
            a.browseId.map { Item(id: $0, kind: .artist, title: a.name, subtitle: "", thumb: nil, song: nil) }
        }
        r.albums = lib.albums.filter { m($0.title) || m($0.artist) }.map {
            Item(id: $0.id, kind: .album, title: $0.title, subtitle: $0.artist, thumb: $0.thumb, song: nil)
        }
        r.ordered = r.artists + r.songs.map { Item(id: $0.id, kind: .song, title: $0.title, subtitle: $0.artistLine, thumb: $0.thumb, song: $0) } + r.albums
        query = "lib:" + q
        results = r
    }

    static func provisionalResults(_ items: [Item]) -> SearchResults {
        var r = SearchResults()
        r.ordered = items
        r.top = items.first { $0.kind == .artist }
        for it in items {
            switch it.kind {
            case .song: if let s = it.song { r.songs.append(s) }
            case .video: if let s = it.song { r.videos.append(s) }
            case .album: r.albums.append(it)
            case .artist: r.artists.append(it)
            case .playlist: r.playlists.append(it)
            }
        }
        return r
    }

    /// Lien YouTube collé : lecture du titre, ou ouverture de la playlist / de l'artiste / de l'album.
    private func open(_ link: YouTubeLink) {
        switch link {
        case .playlist(let id): router.go(.playlist(id))
        case .artist(let id): router.go(.artist(id))
        case .album(let id): router.go(.album(id))
        case .video(let id):
            loading = true
            Task {
                if let s = try? await API.shared.song(id) {
                    Player.shared.startRadio(from: s)
                    router.expandPlayer()
                } else {
                    error = "Impossible d'ouvrir ce lien"
                }
                loading = false
            }
        }
    }
}

/// Ligne de résultat direct dans les suggestions.
private struct LiveRow: View {
    let item: Item
    var body: some View {
        HStack(spacing: 12) {
            Group {
                if item.kind == .artist {
                    ArtistAvatar(url: item.thumb, size: 40)
                } else {
                    Artwork(url: item.thumb, size: 40, radius: 6).frame(width: 40, height: 40)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Text(subtitle).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private var subtitle: String {
        switch item.kind {
        case .artist: return "Artiste"
        case .album: return "Album" + (item.subtitle.isEmpty ? "" : " · " + item.subtitle)
        case .playlist: return "Playlist"
        default: return "Titre" + (item.subtitle.isEmpty ? "" : " · " + item.subtitle)
        }
    }
}

/// Contenu de la page (résultats, ou styles à parcourir). Ne dépend pas du texte tapé :
/// SwiftUI ne la recalcule que si les résultats changent.
private struct SearchPage: View, Equatable {
    let results: SearchResults?
    let query: String
    let loading: Bool
    let provisional: Bool
    let error: String?
    let recentRaw: String
    let onSearch: (String) -> Void
    let onClearRecents: () -> Void

    static func == (a: SearchPage, b: SearchPage) -> Bool {
        a.results == b.results && a.query == b.query && a.loading == b.loading && a.provisional == b.provisional
            && a.error == b.error && a.recentRaw == b.recentRaw
    }

    private var recents: [String] { recentRaw.split(separator: "\n").map(String.init) }

    var body: some View {
            VStack(alignment: .leading, spacing: 22) {
                if loading && results == nil {
                    LoadingView()
                } else if let error {
                    ErrorView(message: error) { onSearch(query) }
                } else if let r = results {
                    if r.isEmpty {
                        ContentUnavailableView.search(text: query.hasPrefix("lib:") ? String(query.dropFirst(4)) : query)
                    } else {
                        ResultsView(results: r)
                            .id(query)
                            .overlay(alignment: .top) {
                                if provisional {
                                    ProgressView().tint(Theme.secondary).padding(.top, -14)
                                }
                            }
                    }
                } else {
                    browse
                }
                BottomSpacer()
            }
            .padding(.top, 6)
            .tracksScroll()
    }

    /// État vide : catégories à parcourir (les recherches récentes s'affichent quand on touche le champ).
    private var browse: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Parcourir les catégories").font(.sectionTitle).foregroundStyle(Theme.text)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(Array(Genre.all.enumerated()), id: \.element.id) { i, g in
                    GenreTile(genre: g) { Router.shared.go(.genre(g.id)) }
                }
            }
        }
        .padding(.horizontal, Theme.gutter)
    }
}

/// Liens YouTube / YouTube Music reconnus dans la recherche.
enum YouTubeLink: Equatable {
    case video(String), playlist(String), artist(String), album(String)

    static func parse(_ text: String) -> YouTubeLink? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.contains("youtu"), let c = URLComponents(string: t.hasPrefix("http") ? t : "https://" + t),
              let host = c.host?.lowercased(), host.contains("youtu") else { return nil }
        var q: [String: String] = [:]
        for i in c.queryItems ?? [] where q[i.name] == nil { q[i.name] = i.value }
        let parts = c.path.split(separator: "/").map(String.init)
        if let list = q["list"], !list.hasPrefix("RD"), q["v"] == nil || parts.first == "playlist" { return .playlist(list) }
        if let v = q["v"] { return .video(v) }
        if host.contains("youtu.be"), let id = parts.first { return .video(id) }
        if parts.first == "shorts" || parts.first == "live", parts.count > 1 { return .video(parts[1]) }
        if parts.first == "channel", parts.count > 1 { return .artist(parts[1]) }
        if parts.first == "browse", parts.count > 1 {
            return parts[1].hasPrefix("MPRE") ? .album(parts[1]) : parts[1].hasPrefix("UC") ? .artist(parts[1]) : nil
        }
        if let list = q["list"] { return .playlist(list) }
        return nil
    }
}

/// Tuile de catégorie, comme « Parcourir les catégories » d'Apple Music : rectangle arrondi
/// rempli d'une photo teintée de la couleur du style, nom en blanc en bas à gauche.
private struct GenreTile: View {
    let genre: Genre
    let action: () -> Void
    @State private var photo: URL?

    var body: some View {
        Button {
            action()
        } label: {
            ZStack(alignment: .bottomLeading) {
                GenreArt(genre: genre, photo: photo)
                Text(genre.name)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
            .aspectRatio(1.5, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(PressStyle(scale: 0.96))
        .task {
            guard photo == nil, let first = genre.seeds.first,
                  let a = await ArtistResolver.shared.resolve(first), let u = a.thumb else { return }
            withAnimation(.easeOut(duration: 0.3)) { photo = u }
        }
    }
}

struct ResultsView: View {
    let results: SearchResults
    private var player: Player { Player.shared }
    @State private var filter: Filter = .all
    @State private var artistPage: ArtistPage?
    @Namespace private var chipNS

    enum Filter: String, CaseIterable { case all = "Meilleurs résultats", songs = "Titres", artists = "Artistes", albums = "Albums", playlists = "Playlists" }

    private var available: [Filter] {
        Filter.allCases.filter {
            switch $0 {
            case .all: return true
            case .songs: return !results.songs.isEmpty
            case .artists: return !results.artists.isEmpty
            case .albums: return !results.albums.isEmpty
            case .playlists: return !results.playlists.isEmpty
            }
        }
    }

    private var topArtist: Item? { results.top?.kind == .artist ? results.top : nil }

    /// Titres joués quand on touche une ligne : tous les titres de la liste, dans l'ordre affiché.
    private var playable: [Song] { results.ordered.compactMap { $0.kind == .song ? $0.song : nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if available.count > 1 { chips }
            Group {
                switch filter {
                case .all: all
                case .songs: rows(results.songs.map { Item(id: $0.id, kind: .song, title: $0.title, subtitle: $0.artistLine, thumb: $0.thumb, song: $0) }, songs: results.songs)
                case .artists: rows(results.artists, songs: [])
                case .albums: grid(results.albums)
                case .playlists: grid(results.playlists)
                }
            }
            .id(filter)
        }
        .task(id: topArtist?.id) { await loadArtist() }
    }

    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(available, id: \.self) { f in
                    Button {
                        withAnimation(Theme.spring) { filter = f }
                    } label: {
                        Text(f.rawValue)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(filter == f ? Color.black : Theme.text)
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                            .background {
                                if filter == f {
                                    Capsule().fill(.white).matchedGeometryEffect(id: "chip", in: chipNS)
                                } else {
                                    Capsule().fill(Theme.card)
                                }
                            }
                    }
                    .buttonStyle(PressStyle(scale: 0.92))
                }
            }
        }
        .contentMargins(.horizontal, Theme.gutter, for: .scrollContent)
        .scrollIndicators(.hidden)
    }

    // MARK: Meilleurs résultats

    @ViewBuilder
    private var all: some View {
        VStack(alignment: .leading, spacing: 26) {
            if let a = topArtist {
                ArtistResult(item: a, page: artistPage, playAll: { playArtist(a) }, mix: { mixArtist(a) })
                    .padding(.horizontal, Theme.gutter)
            }
            let list = results.ordered.filter { $0.id != topArtist?.id }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(list.prefix(30).enumerated()), id: \.element.id) { i, it in
                    ResultRow(item: it, showDivider: i < min(30, list.count) - 1, prefetch: i < 4) { open(it, in: playable) }
                }
            }
            .padding(.horizontal, Theme.gutter)

            if let a = topArtist, let p = artistPage {
                if let bid = p.songsBrowseId {
                    Button {
                        Router.shared.go(.playlist(bid))
                    } label: {
                        HStack {
                            Text("Tous les titres de \(a.title)").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.tertiary)
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 52)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(PressStyle(scale: 0.98))
                    .padding(.horizontal, Theme.gutter)
                }
                if !p.releases.isEmpty {
                    ShelfView(shelf: Shelf(title: "Albums et singles", items: p.releases))
                }
                if !p.similar.isEmpty {
                    ShelfView(shelf: Shelf(title: "Artistes similaires", items: p.similar))
                }
            }
        }
    }

    private func rows(_ items: [Item], songs: [Song]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, it in
                ResultRow(item: it, showDivider: i < items.count - 1, prefetch: i < 4) { open(it, in: songs) }
            }
        }
        .padding(.horizontal, Theme.gutter)
    }

    private func grid(_ items: [Item]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14, alignment: .top), GridItem(.flexible(), spacing: 14, alignment: .top)], spacing: 20) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, it in
                ItemCard(item: it, width: 168)
            }
        }
        .padding(.horizontal, Theme.gutter)
    }

    private func open(_ it: Item, in songs: [Song]) {
        if let s = it.song {
            if it.kind == .video {
                player.startRadio(from: s)
            } else if let i = songs.firstIndex(of: s) {
                player.play(songs, at: i)
            } else {
                player.startRadio(from: s)
            }
        } else if let r = it.route {
            Router.shared.go(r)
        }
    }

    // MARK: Artiste en tête : toute sa musique, ou son mix

    private func loadArtist() async {
        guard let a = topArtist else { artistPage = nil; return }
        if let m = API.memoryArtist(a.id) { artistPage = m } else if let c = await API.cachedArtist(a.id) { artistPage = c }
        if let p = try? await API.shared.artist(a.id) {
            withAnimation(Theme.spring) { artistPage = p }
            // Les boutons « Tout écouter » / « Mix » démarrent sans attente.
            if let first = p.songs.first { await Prefetcher.shared.visible(first.id) }
        }
    }

    private func artistSongs(_ a: Item) -> [Song] {
        var out = artistPage?.songs ?? []
        for s in results.songs where s.artists.contains(where: { $0.id == a.id || $0.name.caseInsensitiveCompare(a.title) == .orderedSame }) && !out.contains(s) {
            out.append(s)
        }
        return out
    }

    private func playArtist(_ a: Item) { ArtistPlayback.playAll(a, page: artistPage, known: artistSongs(a)) }
    private func mixArtist(_ a: Item) { ArtistPlayback.mix(a, page: artistPage, known: artistSongs(a)) }
}

/// Lecture d'un artiste depuis la recherche : tous ses titres, ou son mix.
@MainActor
enum ArtistPlayback {
    private static var player: Player { Player.shared }

    private static func page(_ a: Item, _ p: ArtistPage?) async -> ArtistPage? {
        if let p { return p }
        return try? await API.shared.artist(a.id)
    }

    /// Tous ses titres : lecture immédiate des titres connus, la liste complète arrive ensuite.
    static func playAll(_ a: Item, page p0: ArtistPage?, known: [Song]) {
        if !known.isEmpty { player.play(known) }
        Task {
            guard let p = await page(a, p0) else { return }
            if known.isEmpty, !p.songs.isEmpty { player.play(p.songs) }
            guard let bid = p.songsBrowseId, let full = try? await API.shared.fullPlaylist(bid, limit: 400) else { return }
            let have = Set(player.queue.map(\.id))
            player.appendQuietly(full.songs.filter { !have.contains($0.id) })
            Metrics.log("tout écouter « \(a.title) » : \(full.songs.count) titres, file = \(player.queue.count)")
        }
    }

    /// Mix de l'artiste (sa radio : ses titres et ceux qui lui ressemblent).
    static func mix(_ a: Item, page p0: ArtistPage?, known: [Song]) {
        Task {
            let p = await page(a, p0)
            let first = known.first ?? p?.songs.first
            if let rid = p?.radioId {
                player.playMix(playlistId: rid, fallback: first.map { [$0] } ?? [])
                Metrics.log("mix « \(a.title) » : \(rid)")
            } else if let s = first {
                player.startRadio(from: s)
            }
        }
    }
}

/// En-tête d'artiste (meilleur résultat) : photo, nom, et deux boutons.
private struct ArtistResult: View {
    let item: Item
    let page: ArtistPage?
    let playAll: () -> Void
    let mix: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                if let r = item.route { Router.shared.go(r) }
            } label: {
                HStack(spacing: 14) {
                    ArtistAvatar(url: item.thumb, size: 68)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1)
                        Text(page.map { $0.subscribers.isEmpty ? "Artiste" : "Artiste · " + $0.subscribers } ?? "Artiste")
                            .font(.system(size: 14)).foregroundStyle(Theme.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.98))
            HStack(spacing: 10) {
                CapsuleButton(title: "Tout écouter", icon: "play.fill", action: playAll)
                CapsuleButton(title: "Mix", icon: "dot.radiowaves.left.and.right", action: mix)
            }
        }
    }
}

/// Ligne de résultat compacte (titre, artiste, album, playlist), façon Apple Music.
struct ResultRow: View {
    let item: Item
    var showDivider = true
    var prefetch = false
    var onTap: () -> Void
    @ObservedObject private var now = Player.shared.now

    private var subtitle: String {
        let sub = item.subtitle.replacingOccurrences(of: " • ", with: " · ")
        let label: String
        switch item.kind {
        case .song: label = "Titre"
        case .video: label = "Clip"
        case .artist: return "Artiste"
        case .album: label = item.subtitle.hasPrefix("Single") || item.subtitle.hasPrefix("EP") ? "" : "Album"
        case .playlist: label = "Playlist"
        }
        if label.isEmpty { return sub }
        return sub.isEmpty ? label : label + " · " + sub
    }

    var body: some View {
        let isCurrent = item.song != nil && now.currentId == item.id
        HStack(spacing: 0) {
            Button {
                onTap()
            } label: {
                HStack(spacing: 12) {
                    Group {
                        if item.kind == .artist {
                            ArtistAvatar(url: item.thumb, size: 50)
                        } else {
                            Artwork(url: item.thumb, size: 50, radius: item.kind == .song || item.kind == .video ? 6 : 8)
                                .frame(width: 50, height: 50)
                                .overlay {
                                    if isCurrent {
                                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.black.opacity(0.45))
                                        EqualizerBars(playing: now.isPlaying, color: .white).scaleEffect(0.8)
                                    }
                                }
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.system(size: 16, weight: isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? now.accent : Theme.text)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if item.song == nil {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.tertiary)
                            .padding(.trailing, 6)
                    }
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowPressStyle())
            if let s = item.song {
                SongMenu(song: s) {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
            }
        }
        .overlay(alignment: .bottom) {
            if showDivider { Rectangle().fill(Theme.separator).frame(height: 0.5).padding(.leading, 62) }
        }
        .task(id: item.id) {
            // Seulement les premières lignes : précharger 30 flux encombrerait le réseau du téléphone.
            guard prefetch, item.song != nil else { return }
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            await Prefetcher.shared.visible(item.id)
        }
    }
}
