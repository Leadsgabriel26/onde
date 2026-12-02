import SwiftUI

/// Page d'album ou de playlist, comme Apple Music.
struct CollectionView: View {
    let id: String
    let isAlbum: Bool
    @State private var page: CollectionPage?
    @State private var error: String?
    @State private var palette: Palette?
    @State private var scrolled = false
    @State private var saved = false
    private var player: Player { Player.shared }

    private var shareURL: URL {
        URL(string: "https://music.youtube.com/\(isAlbum ? "browse/\(id)" : "playlist?list=\(id)")")!
    }

    init(id: String, isAlbum: Bool) {
        self.id = id
        self.isAlbum = isAlbum
        _page = State(initialValue: API.memoryCollection(id, isAlbum: isAlbum))
    }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            if let p = page {
                content(p)
            } else if let error {
                ErrorView(message: error) { Task { await load() } }.padding(.top, 80)
            } else {
                VStack(spacing: 20) {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.placeholder).frame(width: 260, height: 260)
                    LoadingView()
                }
                .padding(.top, 60)
                .frame(maxWidth: .infinity)
            }
        }
        .onReceive(Router.shared.$scrollTarget) { t in
            guard let t else { return }
            withAnimation(.easeInOut(duration: 1.2)) { proxy.scrollTo(t, anchor: .top) }
        }
        }
        .scrollIndicators(.hidden)
        .background {
            // Fond teinté par la pochette (gris pour une pochette grise), comme Apple Music.
            (palette?.base ?? Theme.background).ignoresSafeArea()
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(page?.title ?? "").font(.system(size: 17, weight: .semibold)).lineLimit(1).opacity(scrolled ? 1 : 0)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShareLink(item: shareURL) {
                    Image(systemName: "square.and.arrow.up")
                }
                .tint(Theme.text)
                if let p = page, !p.songs.isEmpty {
                    Menu {
                        Button { saveToLibrary(p); saved = true } label: { Label("Ajouter à la bibliothèque", systemImage: "plus") }
                        Button { Downloads.shared.download(p.songs) } label: { Label("Télécharger", systemImage: "arrow.down.circle") }
                        Menu {
                            Button { Library.shared.newPlaylistFor = p.songs } label: { Label("Nouvelle playlist…", systemImage: "plus") }
                            ForEach(Library.shared.playlists) { pl in
                                Button(pl.name) { Library.shared.add(p.songs, to: pl.id) }
                            }
                        } label: { Label("Ajouter à une playlist…", systemImage: "text.badge.plus") }
                        Divider()
                        Button { player.playNext(p.songs) } label: { Label("Lire ensuite", systemImage: "text.line.first.and.arrowtriangle.forward") }
                        Button { player.playLast(p.songs) } label: { Label("Lire en dernier", systemImage: "text.line.last.and.arrowtriangle.forward") }
                        Button { player.startRadio(from: p.songs[0]) } label: { Label("Créer une station", systemImage: "dot.radiowaves.left.and.right") }
                        if let aid = p.artists.first?.id {
                            Button { Router.shared.go(.artist(aid)) } label: { Label("Aller à l'artiste", systemImage: "music.microphone") }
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

    private func saveToLibrary(_ p: CollectionPage) {
        if !isAlbum, let existing = Library.shared.imported(id) {
            Library.shared.replaceSongs(existing.id, with: p.songs)
        } else {
            Library.shared.create(name: p.title, songs: p.songs, sourceId: isAlbum ? nil : id)
        }
    }

    @ViewBuilder
    private func content(_ p: CollectionPage) -> some View {
        let total = p.songs.reduce(0) { $0 + $1.duration }
        let albumArtists = p.artists.map(\.name).joined(separator: ", ")
        VStack(spacing: 0) {
            // En-tête Apple Music : pochette centrée, titre, artiste coloré, infos, puis
            // [aléatoire]  [▶ Lecture]  [+]
            VStack(spacing: 0) {
                GeometryReader { g in
                    Artwork(url: p.thumb, size: g.size.width, radius: 10, icon: isAlbum ? "square.stack" : "music.note.list")
                        .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
                }
                .aspectRatio(1, contentMode: .fit)
                .padding(.horizontal, 62)
                .padding(.top, 8)

                Text(p.title)
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.top, 18)
                    .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < 100 } action: { scrolled = $0 }
                if !albumArtists.isEmpty {
                    Button {
                        if let aid = p.artists.first?.id { Router.shared.go(.artist(aid)) }
                    } label: {
                        Text(albumArtists)
                            .font(.system(size: 19))
                            .foregroundStyle(palette?.accent ?? Theme.brand)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
                if !p.subtitle.isEmpty {
                    Text(p.subtitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                        .padding(.top, 5)
                }

                HStack(spacing: 18) {
                    CircleGlassButton(icon: "shuffle") { player.play(p.songs, shuffled: true) }
                    Button { player.play(p.songs) } label: {
                        Label("Lecture", systemImage: "play.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.black)
                            .frame(width: 150, height: 46)
                            .background(.white, in: Capsule())
                    }
                    .buttonStyle(PressStyle(scale: 0.96))
                    CircleGlassButton(icon: saved ? "checkmark" : "plus") {
                        guard !saved else { return }
                        saveToLibrary(p)
                        withAnimation(.snappy) { saved = true }
                    }
                }
                .padding(.top, 18)
                .padding(.bottom, 16)
            }
            .padding(.horizontal, Theme.gutter)
            .frame(maxWidth: .infinity)

            Rectangle().fill(Theme.separator).frame(height: 0.5).padding(.leading, Theme.gutter)

            LazyVStack(spacing: 0) {
                ForEach(Array(p.songs.enumerated()), id: \.offset) { i, s in
                    // Album : titre seul (comme Apple Music), l'artiste seulement s'il diffère de celui de l'album.
                    SongRow(song: s, index: isAlbum ? i + 1 : nil, showArtwork: !isAlbum,
                            showSubtitle: !isAlbum || s.artistLine != albumArtists,
                            showDivider: i < p.songs.count - 1) {
                        player.play(p.songs, at: i)
                    }
                    .id("row\(i)")
                }
            }
            .padding(.horizontal, Theme.gutter)

            if !p.songs.isEmpty {
                Text([titres(p.songs.count), total > 0 ? minutes(total) : ""].filter { !$0.isEmpty }.joined(separator: ", "))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.gutter)
                    .padding(.top, 18)
            }
            BottomSpacer()
        }
    }

    private func minutes(_ seconds: Int) -> String {
        let m = max(1, seconds / 60)
        if m >= 60 { return "\(m / 60) h \(m % 60) min" }
        return m == 1 ? "1 minute" : "\(m) minutes"
    }

    private func load() async {
        if page == nil, let c = await API.cachedCollection(id, isAlbum: isAlbum) { page = c }
        if let u = page?.thumb, palette == nil { palette = ImagePipeline.shared.cachedPalette(u) }
        do {
            let p = isAlbum ? try await API.shared.album(id) : try await API.shared.playlist(id)
            if page == nil { withAnimation(Theme.spring) { page = p } } else { page = p }
            error = nil
        } catch {
            if page == nil { self.error = error.localizedDescription }
        }
        if let u = page?.thumb {
            let pal = await ImagePipeline.shared.palette(u)
            withAnimation(.easeOut(duration: 0.6)) { palette = pal }
        }
    }
}
