import SwiftUI
import UIKit

// MARK: - Ma musique

struct LibraryView: View {
    @ObservedObject private var library = Library.shared
    @ObservedObject private var router = Router.shared
    @State private var renameTarget: UUID?
    @State private var renameText = ""
    @State private var deleteTarget: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header.tracksScroll()

                // Épinglés (appui long sur une playlist › Épingler)
                if !pinnedItems.isEmpty {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 3), spacing: 16) {
                        ForEach(pinnedItems, id: \.key) { p in
                            PinnedTile(item: p)
                        }
                    }
                    .padding(.horizontal, Theme.gutter)
                }

                // Rubriques, comme la Bibliothèque d'Apple Music
                VStack(spacing: 0) {
                    ForEach(Array(sections.enumerated()), id: \.element) { i, sec in
                        Button {
                            router.go(.library(sec))
                        } label: {
                            HStack(spacing: 16) {
                                Image(systemName: sec.icon)
                                    .font(.system(size: 19, weight: .regular))
                                    .foregroundStyle(Theme.brand)
                                    .frame(width: 30)
                                Text(sec.title)
                                    .font(.system(size: 20))
                                    .foregroundStyle(Theme.text)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(Theme.tertiary)
                            }
                            .frame(height: 50)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(RowPressStyle())
                        .overlay(alignment: .bottom) {
                            if i < sections.count - 1 {
                                Rectangle().fill(Theme.separator).frame(height: 0.5).padding(.leading, 46)
                            }
                        }
                    }
                }
                .padding(.horizontal, Theme.gutter)

                // Ajouts récents : grille de pochettes
                if !recentlyAdded.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Ajouts récents").font(.sectionTitle).foregroundStyle(Theme.text)
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 16, alignment: .top), GridItem(.flexible(), spacing: 16, alignment: .top)], spacing: 20) {
                            ForEach(Array(recentlyAdded.enumerated()), id: \.element.key) { i, it in
                                RecentTile(item: it)
                                    .contextMenu { pinMenu(it.key) }
                            }
                        }
                    }
                    .padding(.horizontal, Theme.gutter)
                }
                BottomSpacer()
            }
        }
        .scrollIndicators(.hidden)
        .background(Theme.background)
        .toolbar(.hidden, for: .navigationBar)
        .topFade()
    }

    private var sections: [LibrarySection] { [.playlists, .artists, .albums, .songs, .downloads, .recent] }

    private var header: some View {
        HStack(alignment: .bottom) {
            Text("Bibliothèque")
                .font(.screenTitle)
                .foregroundStyle(Theme.text)
            Spacer()
            // Comme Apple Music : la photo de profil ouvre le compte et les réglages.
            Button { router.showSettings = true } label: {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 34))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 38, height: 38)
            }
            .buttonStyle(PressStyle(scale: 0.9))
            .padding(.bottom, 4)
        }
        .padding(.horizontal, Theme.gutter)
        .padding(.top, 12)
    }

    @ViewBuilder
    private func pinMenu(_ key: String) -> some View {
        Button { library.togglePin(key) } label: {
            Label(library.isPinned(key) ? "Désépingler" : "Épingler", systemImage: library.isPinned(key) ? "pin.slash" : "pin")
        }
    }

    private var pinnedItems: [LibTileItem] { library.pinned.compactMap { LibTileItem.make($0, library) } }

    /// Playlists (les plus récentes d'abord) puis albums des titres aimés.
    private var recentlyAdded: [LibTileItem] {
        let pls = library.playlists.sorted { $0.created > $1.created }.map { LibTileItem.playlist($0) }
        let albums = library.albums.prefix(12).map { LibTileItem.album($0) }
        return Array((pls + albums).prefix(12))
    }
}

/// Élément affichable en tuile (épinglé ou ajout récent).
struct LibTileItem {
    let key: String
    let title: String
    let subtitle: String
    let urls: [URL]
    let icon: String
    let special: Bool      // Titres aimés / Récents : tuile en couleur
    let route: Route

    @MainActor
    static func make(_ key: String, _ lib: Library) -> LibTileItem? {
        switch key {
        case "liked":
            return LibTileItem(key: key, title: "Titres favoris", subtitle: titres(lib.liked.count), urls: [], icon: "star.fill", special: true, route: .liked)
        case "history":
            return LibTileItem(key: key, title: "Récents", subtitle: titres(lib.history.count), urls: lib.history.compactMap(\.thumb), icon: "clock.arrow.circlepath", special: false, route: .history)
        default:
            guard key.hasPrefix("pl:"), let id = UUID(uuidString: String(key.dropFirst(3))), let p = lib.playlist(id) else { return nil }
            return playlist(p)
        }
    }

    static func playlist(_ p: UserPlaylist) -> LibTileItem {
        LibTileItem(key: "pl:" + p.id.uuidString, title: p.name, subtitle: "Playlist · " + titres(p.songs.count),
                    urls: p.songs.compactMap(\.thumb), icon: "music.note.list", special: false, route: .userPlaylist(p.id))
    }

    static func album(_ a: Library.LibAlbum) -> LibTileItem {
        LibTileItem(key: "al:" + a.id, title: a.title, subtitle: a.artist, urls: a.thumb.map { [$0] } ?? [],
                    icon: "square.stack", special: false, route: .album(a.id))
    }
}

/// Tuile épinglée (petite, 3 par ligne).
private struct PinnedTile: View {
    let item: LibTileItem
    @ObservedObject private var library = Library.shared

    var body: some View {
        Button {
            Router.shared.go(item.route)
        } label: {
            VStack(spacing: 6) {
                GeometryReader { g in
                    cover(g.size.width)
                }
                .aspectRatio(1, contentMode: .fit)
                Text(item.title)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
            }
        }
        .buttonStyle(PressStyle(scale: 0.95))
        .contextMenu {
            Button { library.togglePin(item.key) } label: { Label("Désépingler", systemImage: "pin.slash") }
        }
    }

    @ViewBuilder
    private func cover(_ w: CGFloat) -> some View {
        if item.special {
            ZStack {
                Theme.brandGradient
                Image(systemName: item.icon).font(.system(size: w * 0.34, weight: .bold)).foregroundStyle(.white)
            }
            .frame(width: w, height: w)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            Mosaic(urls: item.urls, size: w, radius: 8, icon: item.icon)
        }
    }
}

/// Tuile « Ajouts récents » (2 par ligne, pochette + titre + sous-titre).
private struct RecentTile: View {
    let item: LibTileItem

    var body: some View {
        Button {
            Router.shared.go(item.route)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                GeometryReader { g in
                    Mosaic(urls: item.urls, size: g.size.width, radius: 8, icon: item.icon)
                }
                .aspectRatio(1, contentMode: .fit)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.system(size: 13)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(item.subtitle).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
            }
        }
        .buttonStyle(PressStyle(scale: 0.96))
    }
}

// MARK: - Rubriques (Playlists, Artistes, Albums, Titres)

struct LibrarySectionView: View {
    let section: LibrarySection
    @ObservedObject private var library = Library.shared
    @ObservedObject private var router = Router.shared
    @State private var renameTarget: UUID?
    @State private var renameText = ""
    @State private var deleteTarget: UUID?
    @ObservedObject private var downloads = Downloads.shared
    /// Tri (comme Apple Music) : récent, titre, artiste.
    @AppStorage("sort.albums") private var albumSort = "recent"
    @AppStorage("sort.songs") private var songSort = "title"

    var body: some View {
        Group {
            switch section {
            case .playlists: playlists
            case .artists: artists
            case .albums: albums
            case .songs, .recent: songs
            case .downloads: downloaded
            }
        }
        .scrollIndicators(.hidden)
        .background(Theme.background)
        .navigationTitle(section.title)
        .navigationBarTitleDisplayMode(.large)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            if section == .albums || section == .songs {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Trier par", selection: section == .albums ? $albumSort : $songSort) {
                            Text("Ajout récent").tag("recent")
                            Text("Titre").tag("title")
                            Text("Artiste").tag("artist")
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down").font(.system(size: 15, weight: .semibold))
                    }
                }
            }
        }
    }

    // Téléchargés : écoute sans réseau.
    private var downloaded: some View {
        let list = downloads.songs
        return ScrollView {
            LazyVStack(spacing: 0) {
                if list.isEmpty {
                    empty("Touche ⋯ › Télécharger sur un titre, un album ou une playlist pour l'écouter sans réseau.")
                } else {
                    HStack(spacing: 12) {
                        CapsuleButton(title: "Lecture", icon: "play.fill") { Player.shared.play(list) }
                        CapsuleButton(title: "Aléatoire", icon: "shuffle") { Player.shared.play(list, shuffled: true) }
                    }
                    .padding(.bottom, 14)
                }
                ForEach(Array(list.enumerated()), id: \.element.id) { i, s in
                    SongRow(song: s, showDivider: i < list.count - 1) { Player.shared.play(list, at: i) }
                }
                BottomSpacer()
            }
            .padding(.horizontal, Theme.gutter)
        }
    }

    // Playlists : « Nouvelle playlist… », Titres aimés, puis les playlists.
    private var playlists: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                Button {
                    library.newPlaylistFor = []
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "plus")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(Theme.brand)
                            .frame(width: 60, height: 60)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        Text("Nouvelle playlist…").font(.system(size: 16)).foregroundStyle(Theme.brand)
                        Spacer()
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowPressStyle())
                Button {
                    router.go(.liked)
                } label: {
                    HStack(spacing: 14) {
                        ZStack {
                            Theme.brandGradient
                            Image(systemName: "star.fill").font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                        }
                        .frame(width: 60, height: 60)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Titres favoris").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                            Text(titres(library.liked.count)).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.tertiary)
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowPressStyle())
                .contextMenu {
                    Button { library.togglePin("liked") } label: {
                        Label(library.isPinned("liked") ? "Désépingler" : "Épingler", systemImage: library.isPinned("liked") ? "pin.slash" : "pin")
                    }
                }
                ForEach(library.playlists) { p in
                    PlaylistRow(playlist: p) { router.go(.userPlaylist(p.id)) }
                        .contextMenu {
                            let key = "pl:" + p.id.uuidString
                            Button { library.togglePin(key) } label: {
                                Label(library.isPinned(key) ? "Désépingler" : "Épingler", systemImage: library.isPinned(key) ? "pin.slash" : "pin")
                            }
                            Button { Player.shared.play(p.songs) } label: { Label("Lire", systemImage: "play.fill") }
                            Button { Player.shared.play(p.songs, shuffled: true) } label: { Label("Lecture aléatoire", systemImage: "shuffle") }
                            Button { renameText = p.name; renameTarget = p.id } label: { Label("Renommer", systemImage: "pencil") }
                            Button(role: .destructive) { deleteTarget = p.id } label: { Label("Supprimer", systemImage: "trash") }
                        }
                }
                BottomSpacer()
            }
            .padding(.horizontal, Theme.gutter)
        }
        .alert("Renommer la playlist", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("Nom", text: $renameText)
            Button("Renommer") { if let id = renameTarget { library.rename(id, to: renameText) } }
            Button("Annuler", role: .cancel) {}
        }
        .confirmationDialog("Supprimer cette playlist ?", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }), titleVisibility: .visible) {
            Button("Supprimer", role: .destructive) { if let id = deleteTarget { library.delete(id) } }
        }
    }

    // Artistes : photo ronde + nom.
    private var artists: some View {
        let list = library.artists
        return ScrollView {
            LazyVStack(spacing: 0) {
                if list.isEmpty { empty("Les artistes de tes titres favoris et de tes playlists apparaîtront ici.") }
                ForEach(list) { a in
                    LibraryArtistRow(artist: a)
                }
                BottomSpacer()
            }
            .padding(.horizontal, Theme.gutter)
        }
    }

    // Albums : grille de pochettes.
    private var albums: some View {
        let list: [Library.LibAlbum] = {
            let a = library.albums
            switch albumSort {
            case "title": return a.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            case "artist": return a.sorted { $0.artist.localizedCaseInsensitiveCompare($1.artist) == .orderedAscending }
            default: return a
            }
        }()
        return ScrollView {
            if list.isEmpty { empty("Les albums de tes titres favoris et de tes playlists apparaîtront ici.").padding(.horizontal, Theme.gutter) }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16, alignment: .top), GridItem(.flexible(), spacing: 16, alignment: .top)], spacing: 20) {
                ForEach(list) { a in
                    RecentTile(item: .album(a))
                }
            }
            .padding(.horizontal, Theme.gutter)
            BottomSpacer()
        }
    }

    // Titres : tous les titres, A → Z.
    private var songs: some View {
        let list: [Song] = {
            let a = section == .recent ? library.history : library.allSongs
            switch songSort {
            case "recent": return a
            case "artist": return a.sorted { $0.artistLine.localizedCaseInsensitiveCompare($1.artistLine) == .orderedAscending }
            default: return a.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            }
        }()
        return ScrollView {
            LazyVStack(spacing: 0) {
                if list.isEmpty {
                    empty("Les titres que tu aimes et ceux de tes playlists apparaîtront ici.")
                } else {
                    HStack(spacing: 12) {
                        CapsuleButton(title: "Lecture", icon: "play.fill") { Player.shared.play(list) }
                        CapsuleButton(title: "Aléatoire", icon: "shuffle") { Player.shared.play(list, shuffled: true) }
                    }
                    .padding(.bottom, 14)
                }
                ForEach(Array(list.enumerated()), id: \.element.id) { i, s in
                    SongRow(song: s, showDivider: i < list.count - 1) { Player.shared.play(list, at: i) }
                }
                BottomSpacer()
            }
            .padding(.horizontal, Theme.gutter)
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15))
            .foregroundStyle(Theme.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
    }
}

/// Ligne d'artiste de la bibliothèque : la photo est retrouvée en arrière-plan (cache disque).
private struct LibraryArtistRow: View {
    let artist: Library.LibArtist
    @State private var photo: URL?
    @State private var browseId: String?

    var body: some View {
        Button {
            Task {
                if let id = browseId ?? artist.browseId {
                    Router.shared.go(.artist(id))
                } else if let a = await ArtistResolver.shared.resolve(artist.name) {
                    Router.shared.go(.artist(a.id))
                }
            }
        } label: {
            HStack(spacing: 14) {
                ArtistAvatar(url: photo, size: 52)
                VStack(alignment: .leading, spacing: 1) {
                    Text(artist.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(titres(artist.count)).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.tertiary)
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .task(id: artist.name) {
            if let a = await ArtistResolver.shared.resolve(artist.name) {
                photo = a.thumb
                browseId = a.id
            }
        }
    }
}

private struct PlaylistRow: View {
    let playlist: UserPlaylist
    let action: () -> Void
    var body: some View {
        Button {
            action()
        } label: {
            HStack(spacing: 14) {
                Mosaic(urls: playlist.songs.compactMap(\.thumb), size: 60, radius: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    HStack(spacing: 5) {
                        if playlist.sourceId != nil {
                            Image(systemName: "play.rectangle.fill").font(.system(size: 11)).foregroundStyle(Theme.tertiary)
                        }
                        Text(titres(playlist.songs.count)).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.tertiary)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
    }
}

/// Couverture en mosaïque 2×2 à partir des pochettes des titres.
struct Mosaic: View {
    let urls: [URL]
    var size: CGFloat
    var radius: CGFloat = 12
    var icon = "music.note.list"

    var body: some View {
        var seen = Set<URL>()
        let u = urls.filter { seen.insert($0).inserted }
        Group {
            if u.count >= 4 {
                let half = size / 2
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Artwork(url: u[0], size: half, radius: 0).frame(width: half, height: half)
                        Artwork(url: u[1], size: half, radius: 0).frame(width: half, height: half)
                    }
                    HStack(spacing: 0) {
                        Artwork(url: u[2], size: half, radius: 0).frame(width: half, height: half)
                        Artwork(url: u[3], size: half, radius: 0).frame(width: half, height: half)
                    }
                }
            } else if let f = u.first {
                Artwork(url: f, size: size, radius: 0)
            } else {
                ZStack {
                    Theme.brandGradient.opacity(0.35)
                    Image(systemName: icon).font(.system(size: size * 0.32, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

// MARK: - Détail d'une playlist (perso, titres aimés, historique)

struct UserPlaylistView: View {
    enum Source: Hashable { case liked, history, playlist(UUID) }
    let source: Source

    @ObservedObject private var library = Library.shared
    private var player: Player { Player.shared }
    @Environment(\.dismiss) private var dismiss
    @State private var editMode: EditMode = .inactive
    @State private var renaming = false
    @State private var renameText = ""
    @State private var confirmDelete = false
    @State private var syncing = false

    private var songs: [Song] {
        switch source {
        case .liked: return library.liked
        case .history: return library.history
        case .playlist(let id): return library.playlist(id)?.songs ?? []
        }
    }

    private var title: String {
        switch source {
        case .liked: return "Titres favoris"
        case .history: return "Écoutés récemment"
        case .playlist(let id): return library.playlist(id)?.name ?? "Playlist"
        }
    }

    var body: some View {
        let list = songs
        List {
            header(list)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 0, leading: Theme.gutter, bottom: 10, trailing: Theme.gutter))
                .moveDisabled(true)
                .deleteDisabled(true)

            if list.isEmpty {
                emptyState
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .deleteDisabled(true)
            }

            ForEach(Array(list.enumerated()), id: \.offset) { i, s in
                SongRow(song: s, showDivider: false) { player.play(list, at: i) }
                    .listRowBackground(Color.clear)
                    .listRowSeparatorTint(Theme.separator)
                    .listRowInsets(EdgeInsets(top: 0, leading: Theme.gutter, bottom: 0, trailing: 12))
            }
            .onDelete(perform: delete)
            .onMove(perform: source == .history ? nil : move)

            Color.clear.frame(height: 140)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .deleteDisabled(true)
                .moveDisabled(true)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .environment(\.editMode, $editMode)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if !list.isEmpty {
                        Button {
                            withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                        } label: {
                            Label(editMode.isEditing ? "Terminer" : (source == .history ? "Retirer des titres" : "Modifier l'ordre"), systemImage: "arrow.up.arrow.down")
                        }
                    }
                    if !list.isEmpty {
                        Button { Downloads.shared.download(list) } label: { Label("Télécharger", systemImage: "arrow.down.circle") }
                    }
                    if case .playlist(let id) = source {
                        Button { renameText = title; renaming = true } label: { Label("Renommer", systemImage: "pencil") }
                        if library.playlist(id)?.sourceId != nil {
                            Button { sync(id) } label: { Label("Mettre à jour depuis YouTube", systemImage: "arrow.clockwise") }
                        }
                        Button(role: .destructive) { confirmDelete = true } label: { Label("Supprimer la playlist", systemImage: "trash") }
                    }
                    if source == .history, !list.isEmpty {
                        Button(role: .destructive) { library.clearHistory() } label: { Label("Effacer l'historique", systemImage: "trash") }
                    }
                } label: {
                    Image(systemName: editMode.isEditing ? "checkmark" : "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                }
            }
        }
        .alert("Renommer la playlist", isPresented: $renaming) {
            TextField("Nom", text: $renameText)
            Button("Renommer") { if case .playlist(let id) = source { library.rename(id, to: renameText) } }
            Button("Annuler", role: .cancel) {}
        }
        .confirmationDialog("Supprimer « \(title) » ?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Supprimer", role: .destructive) {
                if case .playlist(let id) = source {
                    dismiss()
                    library.delete(id)
                }
            }
        }
    }

    private func header(_ list: [Song]) -> some View {
        let total = list.reduce(0) { $0 + $1.duration }
        return VStack(spacing: 16) {
            Group {
                switch source {
                case .liked:
                    ZStack {
                        Theme.brandGradient
                        Image(systemName: "star.fill").font(.system(size: 80, weight: .bold)).foregroundStyle(.white)
                    }
                    .frame(width: 220, height: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                default:
                    Mosaic(urls: list.compactMap(\.thumb), size: 220, radius: 16, icon: source == .history ? "clock.arrow.circlepath" : "music.note.list")
                }
            }
            .shadow(color: .black.opacity(0.45), radius: 24, y: 14)
            .padding(.top, 6)
            VStack(spacing: 4) {
                Text(title).font(.system(size: 24, weight: .bold)).foregroundStyle(Theme.text).multilineTextAlignment(.center)
                Text([titres(list.count), total > 60 ? "\(total / 60) min" : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.tertiary)
                if syncing { ProgressView().tint(Theme.secondary).padding(.top, 4) }
            }
            if !list.isEmpty {
                HStack(spacing: 12) {
                    CapsuleButton(title: "Lecture", icon: "play.fill") { player.play(list) }
                    CapsuleButton(title: "Aléatoire", icon: "shuffle") { player.play(list, shuffled: true) }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: source == .liked ? "star" : "music.note")
                .font(.system(size: 30, weight: .semibold)).foregroundStyle(Theme.tertiary)
            Text(source == .liked ? "Touche ☆ dans le lecteur, ou « Ajouter aux favoris » dans le menu ⋯ d'un titre."
                 : "Ajoute des titres avec le menu ⋯ › Ajouter à une playlist.")
                .font(.system(size: 14)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
    }

    private func delete(_ offsets: IndexSet) {
        switch source {
        case .liked: library.removeLiked(at: offsets)
        case .history: library.removeHistory(at: offsets)
        case .playlist(let id): library.remove(at: offsets, from: id)
        }
    }

    private func move(_ from: IndexSet, _ to: Int) {
        switch source {
        case .liked: library.moveLiked(from: from, to: to)
        case .playlist(let id): library.move(from: from, to: to, in: id)
        case .history: break
        }
    }

    private func sync(_ id: UUID) {
        guard let src = library.playlist(id)?.sourceId else { return }
        syncing = true
        Task {
            if let page = try? await API.shared.fullPlaylist(src), !page.songs.isEmpty {
                library.replaceSongs(id, with: page.songs)
            } else {
                library.show("Impossible de joindre YouTube")
            }
            syncing = false
        }
    }
}

