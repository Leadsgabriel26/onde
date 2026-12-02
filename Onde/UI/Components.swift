import SwiftUI
import UIKit

/// Navigation partagée (onglets, piles de pages, lecteur, barre du bas).
@MainActor
final class Router: ObservableObject {
    static let shared = Router()
    enum Tab: Hashable { case home, radio, search, library }
    enum Panel: Hashable { case artwork, lyrics, queue }

    @Published var tab: Tab = .home {
        didSet { if tab != oldValue { dismissKeyboard(); setCompact(false) } }
    }
    @Published var homePath = NavigationPath()
    @Published var searchPath = NavigationPath()
    @Published var libraryPath = NavigationPath()
    @Published var radioPath = NavigationPath()
    @Published var playerExpanded = false
    @Published var panel: Panel = .artwork
    @Published var searchRequest: String?
    /// (tests) texte tapé dans le champ de recherche
    @Published var searchTyping: String?
    @Published var scrollTarget: String?
    /// Barre du bas réduite : état séparé (ChromeState) pour ne pas redessiner toute l'app.
    var chromeCompact: Bool { ChromeState.shared.compact }
    @Published var showSettings = false

    private var lastY: CGFloat = 0

    func go(_ r: Route) {
        if playerExpanded { withAnimation(Theme.hero) { playerExpanded = false } }
        dismissKeyboard()
        setCompact(false)
        switch tab {
        case .home: homePath.append(r)
        case .search: searchPath.append(r)
        case .library: libraryPath.append(r)
        case .radio: radioPath.append(r)
        }
    }

    func goArtist(_ s: Song) {
        if let id = s.artists.first(where: { $0.id != nil })?.id { go(.artist(id)) }
    }

    func goAlbum(_ s: Song) {
        if let id = s.albumId { go(.album(id)) }
    }

    func expandPlayer() {
        dismissKeyboard()
        withAnimation(Theme.hero) { playerExpanded = true }
    }

    func collapsePlayer() {
        withAnimation(Theme.hero) { playerExpanded = false }
    }

    /// Position du haut du contenu : on réduit la barre en descendant, on la rouvre en remontant.
    func scrolled(to y: CGFloat) {
        let dy = y - lastY
        lastY = y
        if y > -30 {
            setCompact(false)
        } else if dy < -6 {
            setCompact(true)
        } else if dy > 10 {
            setCompact(false)
        }
    }

    func setCompact(_ c: Bool) {
        guard c != ChromeState.shared.compact else { return }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.84)) { ChromeState.shared.compact = c }
    }

    func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

/// Barre du bas réduite ou non (observée uniquement par la barre elle-même).
@MainActor
final class ChromeState: ObservableObject {
    static let shared = ChromeState()
    @Published var compact = false
}

struct RouteDestination: View {
    let route: Route
    var body: some View {
        switch route {
        case .artist(let id): ArtistView(id: id)
        case .album(let id): CollectionView(id: id, isAlbum: true)
        case .playlist(let id): CollectionView(id: id, isAlbum: false)
        case .userPlaylist(let id): UserPlaylistView(source: .playlist(id))
        case .liked: UserPlaylistView(source: .liked)
        case .history: UserPlaylistView(source: .history)
        case .library(let section):
            if section == .recent { UserPlaylistView(source: .history) } else { LibrarySectionView(section: section) }
        case .genre(let id):
            if let g = Genre.all.first(where: { $0.id == id }) { GenreView(genre: g) }
        }
    }
}

// MARK: - Ligne de titre

struct SongRow: View {
    let song: Song
    var index: Int? = nil
    var showArtwork = true
    var showSubtitle = true
    var showDivider = true
    /// Sous-titre personnalisé (ex. « Album · 2025 » sur la page d'artiste) ; sinon les artistes.
    var subtitle: String? = nil
    var onTap: () -> Void

    @ObservedObject private var now = Player.shared.now

    var body: some View {
        let isCurrent = now.currentId == song.id
        HStack(spacing: 0) {
        Button {
            onTap()
        } label: {
            HStack(spacing: 12) {
                if let index {
                    ZStack {
                        if isCurrent {
                            EqualizerBars(playing: now.isPlaying, color: now.accent)
                                .scaleEffect(0.75)
                        } else {
                            Text("\(index)")
                                .font(.system(size: 15, weight: .regular).monospacedDigit())
                                .foregroundStyle(Theme.tertiary)
                        }
                    }
                    .frame(width: 26)
                }
                if showArtwork {
                    Artwork(url: song.thumb, size: 48, radius: 6)
                        .frame(width: 48, height: 48)
                        .overlay {
                            if isCurrent && index == nil {
                                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.black.opacity(0.45))
                                EqualizerBars(playing: now.isPlaying, color: .white).scaleEffect(0.8)
                            }
                        }
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(song.title)
                            .font(.system(size: 16))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        if song.explicit == true { ExplicitBadge() }
                    }
                    if showSubtitle || Downloads.localFile(song.id) != nil {
                    HStack(spacing: 4) {
                        if Downloads.localFile(song.id) != nil {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.secondary)
                        }
                        if showSubtitle {
                            Text(subtitle ?? song.artistLine)
                                .font(.system(size: 13.5))
                                .foregroundStyle(Theme.secondary)
                                .lineLimit(1)
                        }
                    }
                    }
                }
                Spacer(minLength: 8)
            }
            .padding(.vertical, showSubtitle || showArtwork ? 6 : 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
            SongMenu(song: song) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 32, height: 44)
                    .contentShape(Rectangle())
            }
        }
        .overlay(alignment: .bottom) {
            if showDivider {
                Rectangle().fill(Theme.separator).frame(height: 0.5)
                    .padding(.leading, (showArtwork ? 60 : 0) + (index != nil ? 38 : 0))
            }
        }
        .contextMenu { SongMenuItems(song: song) } preview: {
            SongPreview(song: song)
        }
        .task(id: song.id) {
            // Visible plus de 0,35 s : on prépare son flux en arrière-plan.
            try? await Task.sleep(nanoseconds: 350_000_000)
            if !Task.isCancelled { await Prefetcher.shared.visible(song.id) }
        }
    }
}

struct RowPressStyle: ButtonStyle {
    /// Comme Apple Music : surlignage gris bord à bord, immédiat au toucher, qui s'efface au relâcher.
    /// Pas de réduction ni de rebond.
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                Rectangle()
                    .fill(.white.opacity(configuration.isPressed ? 0.1 : 0))
                    .padding(.horizontal, -Theme.gutter)
                    .padding(.vertical, -0.5)
            )
            .animation(configuration.isPressed ? nil : .easeOut(duration: 0.35), value: configuration.isPressed)
    }
}

struct SongPreview: View {
    let song: Song
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Artwork(url: song.thumb, size: 260, radius: 12).frame(width: 260, height: 260)
            Text(song.title).font(.headline).lineLimit(1)
            Text(song.artistLine).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(16)
        .frame(width: 292)
        .background(Theme.elevated)
    }
}

struct SongMenu<Label: View>: View {
    let song: Song
    @ViewBuilder var label: () -> Label
    var body: some View {
        Menu { SongMenuItems(song: song) } label: { label() }
    }
}

/// Options d'un titre (menu ⋯ et appui long), dans l'ordre et avec les mots d'Apple Music.
struct SongMenuItems: View {
    let song: Song
    @ObservedObject private var library = Library.shared
    @ObservedObject private var downloads = Downloads.shared
    var body: some View {
        let liked = library.isLiked(song)
        // Rangée d'icônes en haut du menu, comme Apple Music.
        ControlGroup {
            Button { Player.shared.playNext(song) } label: { Label("Lire ensuite", systemImage: "text.line.first.and.arrowtriangle.forward") }
            Button { Player.shared.addToQueue(song) } label: { Label("Lire en dernier", systemImage: "text.line.last.and.arrowtriangle.forward") }
            ShareLink(item: URL(string: "https://music.youtube.com/watch?v=\(song.id)")!) {
                Label("Partager", systemImage: "square.and.arrow.up")
            }
        }
        .controlGroupStyle(.compactMenu)

        Section {
            Button { library.toggleLike(song) } label: {
                Label(liked ? "Retirer des favoris" : "Ajouter aux favoris", systemImage: liked ? "star.slash" : "star")
            }
            Menu {
                Button { library.newPlaylistFor = [song] } label: { Label("Nouvelle playlist…", systemImage: "plus") }
                if !library.playlists.isEmpty { Divider() }
                ForEach(library.playlists) { p in
                    Button(p.name) { library.add([song], to: p.id) }
                }
            } label: {
                Label("Ajouter à une playlist…", systemImage: "text.badge.plus")
            }
        }
        Section {
            if downloads.isDownloaded(song) {
                Button(role: .destructive) { downloads.remove(song.id) } label: { Label("Supprimer le téléchargement", systemImage: "trash") }
            } else {
                Button { downloads.download([song]) } label: { Label("Télécharger", systemImage: "arrow.down.circle") }
            }
        }
        Section {
            Button { Player.shared.startRadio(from: song) } label: { Label("Créer une station", systemImage: "dot.radiowaves.left.and.right") }
            if song.albumId != nil {
                Button { Router.shared.goAlbum(song) } label: { Label("Aller à l'album", systemImage: "square.stack") }
            }
            if song.artists.contains(where: { $0.id != nil }) {
                Button { Router.shared.goArtist(song) } label: { Label("Aller à l'artiste", systemImage: "music.microphone") }
            }
        }
        Section {
            ShareLink(item: URL(string: "https://music.youtube.com/watch?v=\(song.id)")!) {
                Label("Partager le morceau…", systemImage: "square.and.arrow.up")
            }
        }
    }
}

struct EqualizerBars: View {
    var playing: Bool
    var color: Color
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !playing)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2.5) {
                ForEach(0..<4, id: \.self) { i in
                    let h = playing ? 4 + 12 * abs(sin(t * (3.1 + Double(i) * 0.7) + Double(i) * 1.3)) : 4
                    Capsule().fill(color).frame(width: 3, height: h)
                }
            }
            .frame(height: 16, alignment: .bottom)
        }
    }
}

// MARK: - Cartes

struct AlbumCard: View {
    let item: Item
    var width: CGFloat = 156

    var body: some View {
        Button {
            if let r = item.route { Router.shared.go(r) } else if let s = item.song { Player.shared.play([s]) }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Artwork(url: item.thumb, size: width, radius: 8, icon: item.kind == .playlist ? "music.note.list" : "square.stack")
                    .frame(width: width, height: width)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(item.subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
            }
            .frame(width: width, alignment: .leading)
        }
        .buttonStyle(PressStyle())
    }
}

struct ArtistCard: View {
    let item: Item
    var size: CGFloat = 112

    var body: some View {
        Button {
            Router.shared.go(.artist(item.id))
        } label: {
            VStack(spacing: 8) {
                ArtistAvatar(url: item.thumb, size: size)
                Text(item.title)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
            }
            .frame(width: size + 8)
        }
        .buttonStyle(PressStyle())
    }
}

/// Carte d'un titre dans une étagère horizontale (lance la lecture de l'étagère).
struct SongCard: View {
    let song: Song
    let siblings: [Song]
    var width: CGFloat = 156

    var body: some View {
        Button {
            Player.shared.play(siblings, at: siblings.firstIndex(of: song) ?? 0)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Artwork(url: song.thumb, size: width, radius: 8)
                    .frame(width: width, height: width)
                    .overlay(alignment: .bottomTrailing) { NowPlayingBadge(songId: song.id) }
                Text(song.title).font(.system(size: 13)).foregroundStyle(Theme.text).lineLimit(1)
                Text(song.artistLine).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            .frame(width: width, alignment: .leading)
        }
        .buttonStyle(PressStyle())
        .contextMenu { SongMenuItems(song: song) }
        .task(id: song.id) {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if !Task.isCancelled { await Prefetcher.shared.visible(song.id) }
        }
    }
}

struct ItemCard: View {
    let item: Item
    var siblings: [Song] = []
    var width: CGFloat = 156

    var body: some View {
        switch item.kind {
        case .artist: ArtistCard(item: item, size: width * 0.78)
        case .song, .video:
            if let s = item.song { SongCard(song: s, siblings: siblings.isEmpty ? [s] : siblings, width: width) }
        default: AlbumCard(item: item, width: width)
        }
    }
}

/// Étagère horizontale avec défilement aimanté.
struct ShelfView: View {
    let shelf: Shelf
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: shelf.title, subtitle: subtitle)
            if shelf.isSongs && shelf.items.count > 4 {
                QuickPicks(songs: shelf.songs)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(shelf.items) { it in
                            ItemCard(item: it, siblings: shelf.isSongs ? shelf.songs : [])
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, Theme.gutter, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollIndicators(.hidden)
            }
        }
        .onAppear {
            ImagePipeline.shared.prefetch(shelf.items.prefix(8).compactMap(\.thumb), px: 480)
        }
    }
}

/// Grille horizontale de titres par colonnes de 4 (« Écoute rapide »).
struct QuickPicks: View {
    let songs: [Song]
    var subtitle: ((Song) -> String?)? = nil
    var body: some View {
        let cols = stride(from: 0, to: songs.count, by: 4).map { Array(songs[$0..<min($0 + 4, songs.count)]) }
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(Array(cols.enumerated()), id: \.offset) { _, col in
                    VStack(spacing: 0) {
                        ForEach(Array(col.enumerated()), id: \.element.id) { i, s in
                            SongRow(song: s, showDivider: i < col.count - 1, subtitle: subtitle?(s)) {
                                Player.shared.play(songs, at: songs.firstIndex(of: s) ?? 0)
                            }
                        }
                    }
                    .containerRelativeFrame(.horizontal) { w, _ in w - 56 }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, Theme.gutter, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
    }
}

// MARK: - États

/// Squelette animé (chargement) plutôt qu'un indicateur qui tourne.
struct SkeletonShelf: View {
    var round = false
    @State private var phase = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RoundedRectangle(cornerRadius: 6).fill(Theme.placeholder).frame(width: 160, height: 20)
                .padding(.horizontal, Theme.gutter)
            HStack(spacing: 14) {
                ForEach(0..<3, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: round ? 70 : 8, style: .continuous).fill(Theme.placeholder).frame(width: 150, height: 150)
                        RoundedRectangle(cornerRadius: 4).fill(Theme.placeholder).frame(width: 110, height: 12)
                        RoundedRectangle(cornerRadius: 4).fill(Theme.placeholder).frame(width: 80, height: 10)
                    }
                }
            }
            .padding(.horizontal, Theme.gutter)
        }
        .opacity(phase ? 0.45 : 1)
        .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: phase)
        .onAppear { phase = true }
    }
}

struct LoadingView: View {
    var body: some View {
        VStack(spacing: 30) {
            SkeletonShelf()
            SkeletonShelf(round: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 10)
    }
}

struct ErrorView: View {
    let message: String
    var retry: () -> Void
    var body: some View {
        ContentUnavailableView {
            Label("Impossible de charger", systemImage: "wifi.exclamationmark")
        } description: {
            Text(message)
        } actions: {
            Button("Réessayer", action: retry)
                .buttonStyle(.borderedProminent)
                .tint(Theme.brand)
        }
        .frame(minHeight: 300)
    }
}

/// Espace en bas pour ne pas passer sous le mini-lecteur et la barre d'onglets.
struct BottomSpacer: View {
    // Barre native : le système réserve déjà la place ; barre maison : on laisse passer le mini-lecteur.
    var body: some View { Color.clear.frame(height: UI.native ? 24 : 150) }
}

/// Badge 🅴 « explicite », comme dans Apple Music.
struct ExplicitBadge: View {
    var body: some View {
        Image(systemName: "e.square.fill")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Theme.tertiary)
            .accessibilityLabel("Explicite")
    }
}

/// Petites barres animées sur la pochette du titre en cours (cartes), comme Apple Music.
struct NowPlayingBadge: View {
    let songId: String
    @ObservedObject private var now = Player.shared.now
    var body: some View {
        if now.currentId == songId {
            EqualizerBars(playing: now.isPlaying, color: .white)
                .scaleEffect(0.7)
                .frame(width: 30, height: 30)
                .background(.black.opacity(0.45), in: Circle())
                .padding(8)
                .transition(.opacity)
        }
    }
}
