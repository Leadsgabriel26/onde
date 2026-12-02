import SwiftUI

/// Visuel d'une catégorie (comme Apple Music) : couleur du style + photo d'artiste en noir et blanc fondue dedans.
struct GenreArt: View {
    let genre: Genre
    let photo: URL?
    var body: some View {
        ZStack {
            genre.color
            if let photo {
                GeometryReader { g in
                    Artwork(url: photo, size: max(g.size.width, g.size.height), radius: 0)
                        .frame(width: g.size.width, height: g.size.height)
                        .saturation(0)
                        .brightness(0.12)
                        .contrast(1.1)
                        .blendMode(.multiply)
                        .opacity(0.85)
                }
                .transition(.opacity)
            }
            genre.color.opacity(0.28).blendMode(.overlay)
            LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .center, endPoint: .bottom)
        }
    }
}

/// Page d'une catégorie (ouverte depuis « Parcourir les catégories »), comme dans Apple Music.
struct GenreView: View {
    let genre: Genre
    @State private var photo: URL?
    @State private var artists: [Item] = []
    @State private var songs: [Song] = []
    @State private var playlists: [Item] = []
    @State private var albums: [Item] = []
    @State private var loaded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                hero
                    .padding(.horizontal, Theme.gutter)

                if !loaded && songs.isEmpty {
                    LoadingView()
                }

                if !songs.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: "Titres populaires")
                        QuickPicks(songs: Array(songs.prefix(16)))
                    }
                }
                if !playlists.isEmpty {
                    ShelfView(shelf: Shelf(id: "g-pl-" + genre.id, title: "Playlists", items: playlists))
                }
                if !artists.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: "Artistes essentiels")
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 14) {
                                ForEach(artists) { a in ArtistCard(item: a, size: 112) }
                            }
                        }
                        .contentMargins(.horizontal, Theme.gutter, for: .scrollContent)
                        .scrollIndicators(.hidden)
                    }
                }
                if !albums.isEmpty {
                    ShelfView(shelf: Shelf(id: "g-al-" + genre.id, title: "Albums", items: albums))
                }
                BottomSpacer()
            }
            .padding(.top, 4)
        }
        .scrollIndicators(.hidden)
        .background(Theme.background)
        .navigationTitle(genre.name)
        .navigationBarTitleDisplayMode(.large)
        .task { await load() }
    }

    /// Grande bannière de la catégorie, avec lecture et station.
    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            GenreArt(genre: genre, photo: photo)
            VStack(alignment: .leading, spacing: 12) {
                Text(genre.seeds.prefix(4).joined(separator: ", "))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                HStack(spacing: 10) {
                    Button {
                        if !songs.isEmpty { Player.shared.play(songs) }
                    } label: {
                        Label("Lecture", systemImage: "play.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 18)
                            .frame(height: 40)
                            .background(.white, in: Capsule())
                    }
                    .buttonStyle(PressStyle(scale: 0.95))
                    .disabled(songs.isEmpty)
                    Button {
                        if let a = artists.first { ArtistPlayback.mix(a, page: nil, known: []) }
                    } label: {
                        Label("Station", systemImage: "dot.radiowaves.left.and.right")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .frame(height: 40)
                            .glass(Capsule(), interactive: true)
                    }
                    .buttonStyle(PressStyle(scale: 0.95))
                    .disabled(artists.isEmpty)
                }
            }
            .padding(16)
        }
        .aspectRatio(1.6, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func load() async {
        guard !loaded else { return }
        async let main = try? API.shared.search(genre.name)
        async let pls = try? API.shared.search(genre.name + " playlist")
        // Artistes essentiels : les artistes du style (cache disque, instantané après la 1re fois).
        var found: [Item] = []
        for name in genre.seeds.prefix(8) {
            if let a = await ArtistResolver.shared.resolve(name) {
                found.append(a)
                if photo == nil, let u = a.thumb { withAnimation(.easeOut(duration: 0.3)) { photo = u } }
            }
        }
        withAnimation(Theme.spring) { artists = found }
        let r = await main
        let p = await pls
        withAnimation(Theme.spring) {
            songs = r?.songs ?? []
            var seen = Set<String>()
            playlists = ((p?.playlists ?? []) + (r?.playlists ?? [])).filter { seen.insert($0.id).inserted }
            albums = r?.albums ?? []
            loaded = true
        }
        if let first = songs.first { await Prefetcher.shared.visible(first.id) }
    }
}
