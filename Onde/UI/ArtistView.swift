import SwiftUI

struct ArtistView: View {
    let id: String
    @State private var page: ArtistPage?
    @State private var error: String?
    @State private var showAllBio = false
    @State private var showAllSongs = false
    @State private var palette: Palette?
    @State private var scrolled = false
    private var player: Player { Player.shared }

    init(id: String) {
        self.id = id
        _page = State(initialValue: API.memoryArtist(id))
    }

    var body: some View {
        ScrollView {
            if let p = page {
                content(p)
            } else if let error {
                ErrorView(message: error) { Task { await load() } }
                    .padding(.top, 120)
            } else {
                ArtistSkeleton()
            }
        }
        .modifier(DebugScrollable())
        .scrollIndicators(.hidden)
        .modifier(SharpTopEdge(active: !scrolled))
        .background(Color.black)
        .ignoresSafeArea(edges: .top)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(page?.name ?? "").font(.system(size: 17, weight: .semibold)).opacity(scrolled ? 1 : 0)
            }
            ToolbarItem(placement: .topBarTrailing) {
                if let p = page {
                    Menu {
                        Button { playAll(shuffled: false) } label: { Label("Lecture", systemImage: "play") }
                        Button { playAll(shuffled: true) } label: { Label("Lecture aléatoire", systemImage: "shuffle") }
                        Button {
                            if let rid = p.radioId { player.playMix(playlistId: rid, fallback: p.songs) }
                            else if let first = p.songs.first { player.startRadio(from: first) }
                        } label: { Label("Créer une station", systemImage: "dot.radiowaves.left.and.right") }
                        Divider()
                        ShareLink(item: URL(string: "https://music.youtube.com/channel/\(id)")!) {
                            Label("Partager l'artiste…", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .tint(Theme.text)
                }
            }
        }
        .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
        .toolbarBackground(scrolled ? .visible : .hidden, for: .navigationBar)
        .animation(.easeInOut(duration: 0.2), value: scrolled)
        .task { await load() }
    }

    @ViewBuilder
    private func content(_ p: ArtistPage) -> some View {
        let tint = palette?.accent ?? Theme.brand
        LazyVStack(alignment: .leading, spacing: 28) {
            // En-tête Apple Music : photo carrée bord à bord (s'étire quand on tire), nom en bas à gauche,
            // bouton lecture rond à droite. Pas de ligne d'abonnés ni de boutons sous la photo.
            GeometryReader { g in
                let minY = g.frame(in: .scrollView).minY
                let w = g.size.width
                let h = w + max(0, minY)
                ZStack(alignment: .bottomLeading) {
                    Artwork(url: p.thumb, size: w, radius: 0, icon: "")
                        .frame(width: w, height: h)
                        .offset(y: minY > 0 ? -minY : 0)
                    LinearGradient(stops: [.init(color: .clear, location: 0.55),
                                           .init(color: .black.opacity(0.55), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: h)
                        .offset(y: minY > 0 ? -minY : 0)
                    HStack(alignment: .center) {
                        Text(p.name)
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .minimumScaleFactor(0.6)
                            .shadow(color: .black.opacity(0.25), radius: 8)
                        Spacer(minLength: 12)
                        Button { playAll(shuffled: false) } label: {
                            Image(systemName: "play.fill")
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(Self.isPale(tint) ? .black : .white)
                                .frame(width: 46, height: 46)
                                .background(tint, in: Circle())
                                .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                        }
                        .buttonStyle(PressStyle(scale: 0.88))
                        .opacity(palette == nil ? 0 : 1)
                        .scaleEffect(palette == nil ? 0.8 : 1)
                    }
                    .padding(.horizontal, Theme.gutter)
                    .padding(.bottom, 14)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .tracksScroll()
            .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < 150 } action: { scrolled = $0 }

            // Dernière sortie (comme Apple Music)
            if let latest = p.releases.max(by: { $0.year < $1.year }) {
                LatestReleaseCard(item: latest)
                    .padding(.horizontal, Theme.gutter)
            }

            if !p.songs.isEmpty {
                let years = Dictionary(p.releases.map { ($0.id, $0.year) }, uniquingKeysWith: { a, _ in a })
                let yearsByTitle = Dictionary(p.releases.map { ($0.title.lowercased(), $0.year) }, uniquingKeysWith: { a, _ in a })
                VStack(alignment: .leading, spacing: 10) {
                    if let bid = p.songsBrowseId {
                        SectionHeader(title: "Top titres") { Router.shared.go(.playlist(bid)) }
                    } else {
                        SectionHeader(title: "Top titres")
                    }
                    // Sous-titre « Album · année » comme Apple Music (l'artiste est déjà en titre de page).
                    QuickPicks(songs: p.songs) { s in
                        guard let album = s.album, !album.isEmpty else { return nil }
                        let y = s.albumId.flatMap { years[$0] } ?? yearsByTitle[album.lowercased()] ?? 0
                        // Titre sorti seul : « Printemps - Single · 2025 » comme Apple Music.
                        let name = album.caseInsensitiveCompare(s.title) == .orderedSame ? "\(album) - Single" : album
                        return y > 0 ? "\(name) · \(y)" : name
                    }
                }
            }

            ForEach(Array(p.shelves.enumerated()), id: \.element.id) { i, s in
                ShelfView(shelf: s)
            }

            if !p.description.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("À propos").font(.sectionTitle).foregroundStyle(Theme.text)
                    Text(p.description)
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(showAllBio ? nil : 4)
                        .lineSpacing(3)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .onTapGesture { withAnimation(Theme.spring) { showAllBio.toggle() } }
                .padding(.horizontal, Theme.gutter)
            }
            BottomSpacer()
        }
    }

    /// Couleur presque grise et claire (photo noir et blanc) : icône noire pour rester lisible.
    static func isPale(_ c: Color) -> Bool {
        var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(c).getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
        return sat < 0.2 && b > 0.6
    }

    private func playAll(shuffled: Bool) {
        guard let p = page else { return }
        if shuffled, let sid = p.shuffleId {
            player.playMix(playlistId: sid, fallback: p.songs, shuffled: true)
            return
        }
        // Lecture immédiate des titres connus ; la liste complète arrive ensuite.
        player.play(p.songs, shuffled: shuffled)
        guard let bid = p.songsBrowseId else { return }
        Task {
            guard let more = try? await API.shared.playlist(bid), more.songs.count > p.songs.count else { return }
            let known = Set(p.songs.map(\.id))
            player.appendQuietly(more.songs.filter { !known.contains($0.id) })
        }
    }

    private func load() async {
        if page == nil, let c = await API.cachedArtist(id) { page = c }
        do {
            let p = try await API.shared.artist(id)
            if page == nil { withAnimation(Theme.spring) { page = p } } else { page = p }
            error = nil
        } catch {
            if page == nil { self.error = error.localizedDescription }
        }
        if let u = page?.thumb {
            let pal = await ImagePipeline.shared.palette(u)
            withAnimation(.easeOut(duration: 0.5)) { palette = pal }
        }
    }
}

/// « Dernière sortie » comme Apple Music : pochette, puis date / « Titre - Single » / « 1 titre ».
private struct LatestReleaseCard: View {
    let item: Item
    @State private var count: Int?

    /// « Single », « EP », « Album » d'après le sous-titre YouTube (« Single • 2026 », « 2025 »…).
    private var type: String? {
        let parts = item.subtitle.components(separatedBy: " • ").map { $0.trimmingCharacters(in: .whitespaces) }
        return parts.first { ["Single", "EP", "Album"].contains($0) }
    }

    var body: some View {
        Button {
            if let r = item.route { Router.shared.go(r) }
        } label: {
            HStack(spacing: 14) {
                Artwork(url: item.thumb, size: 100, radius: 6).frame(width: 100, height: 100)
                VStack(alignment: .leading, spacing: 3) {
                    if item.year > 0 {
                        Text(String(item.year))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.secondary)
                    }
                    Text(type.map { "\(item.title) - \($0)" } ?? item.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                    if let count {
                        Text(titres(count))
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.98))
        .task(id: item.id) {
            // Nombre de titres : page de l'album (en cache après la première visite).
            if let c = API.memoryCollection(item.id, isAlbum: true) { count = c.songs.count; return }
            if let c = try? await API.shared.album(item.id) { withAnimation(.easeOut(duration: 0.2)) { count = c.songs.count } }
        }
    }
}

/// Bouton rond en verre (aléatoire / ajouter) de l'en-tête d'album, comme Apple Music.
struct CircleGlassButton: View {
    let icon: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.text)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 46, height: 46)
                .glass(Circle(), interactive: true)
        }
        .buttonStyle(PressStyle(scale: 0.92))
    }
}

/// iOS 26 floute le haut d'une liste sous la barre de navigation : sur une photo plein écran
/// (artiste), Apple Music la garde nette tant qu'on n'a pas défilé.
struct SharpTopEdge: ViewModifier {
    var active: Bool
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(active, for: .top)
        } else {
            content
        }
    }
}

/// Chargement de la page d'artiste : même mise en page que la page finale (photo carrée,
/// dernière sortie, top titres), sans contenu de l'accueil.
private struct ArtistSkeleton: View {
    @State private var pulse = false
    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            Rectangle().fill(Color.white.opacity(0.06))
                .aspectRatio(1, contentMode: .fit)
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 6).fill(Theme.placeholder).frame(width: 100, height: 100)
                VStack(alignment: .leading, spacing: 8) {
                    Capsule().fill(Theme.placeholder).frame(width: 40, height: 9)
                    Capsule().fill(Theme.placeholder).frame(width: 150, height: 13)
                    Capsule().fill(Theme.placeholder).frame(width: 60, height: 10)
                }
            }
            .padding(.horizontal, Theme.gutter)
            VStack(alignment: .leading, spacing: 14) {
                Capsule().fill(Theme.placeholder).frame(width: 120, height: 18)
                ForEach(0..<4, id: \.self) { _ in
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 6).fill(Theme.placeholder).frame(width: 48, height: 48)
                        VStack(alignment: .leading, spacing: 7) {
                            Capsule().fill(Theme.placeholder).frame(width: 140, height: 12)
                            Capsule().fill(Theme.placeholder).frame(width: 90, height: 10)
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.gutter)
        }
        .opacity(pulse ? 0.55 : 1)
        .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulse)
        .onAppear { pulse = true }
    }
}

/// Tests (DEBUG) : défilement d'un nombre de points donné, comme un petit glissement du doigt.
struct DebugScrollable: ViewModifier {
    func body(content: Content) -> some View {
        #if DEBUG
        if #available(iOS 18.0, *) {
            content.modifier(DebugScrollPosition())
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if DEBUG
@available(iOS 18.0, *)
private struct DebugScrollPosition: ViewModifier {
    @State private var position = ScrollPosition()
    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onReceive(NotificationCenter.default.publisher(for: .init("onde.debugScroll"))) { n in
                if let y = n.object as? Double { withAnimation(.easeOut(duration: 0.4)) { position.scrollTo(y: y) } }
            }
    }
}
#endif
