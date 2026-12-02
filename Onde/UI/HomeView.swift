import SwiftUI

struct HomeView: View {
    @ObservedObject private var store = HomeStore.shared
    @ObservedObject private var taste = Taste.shared
    @State private var editTaste = false

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        switch h {
        case 5..<12: return "Bonjour"
        case 12..<18: return "Bon après-midi"
        case 18..<23: return "Bonsoir"
        default: return "Bonne nuit"
        }
    }

    var body: some View {
        let f = store.feed
        ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 34) {
                header
                    .tracksScroll()

                if store.isEmpty {
                    if let e = store.error {
                        ErrorView(message: e) { store.refresh() }
                    } else {
                        LoadingView()
                    }
                }

                if !f.mixes.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: "Meilleurs choix pour toi")
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 14) {
                                ForEach(Array(f.mixes.enumerated()), id: \.element.id) { i, m in
                                    MixCard(mix: m, caption: i == 0 ? "Mix personnalisé" : "Inspiré par \(m.title)")
                                }
                            }
                            .scrollTargetLayout()
                        }
                        .contentMargins(.horizontal, Theme.gutter, for: .scrollContent)
                        .scrollTargetBehavior(.viewAligned)
                        .scrollIndicators(.hidden)
                    }
                    .id("mixes")
                }

                RecentlyPlayedShelf()

                if !f.quick.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: "Titres pour toi")
                        QuickPicks(songs: f.quick)
                    }
                    .id("quick")
                }

                if !f.releases.isEmpty {
                    ShelfView(shelf: Shelf(id: "releases", title: "Nouveautés pour toi", items: f.releases))
                    .id("releases")
                }

                if !taste.profile.artists.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: "Tes artistes favoris") { editTaste = true }
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 14) {
                                ForEach(taste.profile.artists) { a in ArtistCard(item: a, size: 84) }
                                Button { editTaste = true } label: {
                                    VStack(spacing: 8) {
                                        Image(systemName: "plus")
                                            .font(.system(size: 26, weight: .semibold))
                                            .foregroundStyle(Theme.brand)
                                            .frame(width: 84, height: 84)
                                            .background(Theme.card, in: Circle())
                                        Text("Modifier").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.secondary)
                                    }
                                    .frame(width: 92)
                                }
                                .buttonStyle(PressStyle())
                            }
                        }
                        .contentMargins(.horizontal, Theme.gutter, for: .scrollContent)
                        .scrollIndicators(.hidden)
                    }
                    .id("artists")
                }

                if !f.similar.isEmpty {
                    ShelfView(shelf: Shelf(id: "similar", title: "Artistes à découvrir", items: f.similar))
                    .id("similar")
                }

                ForEach(Array(f.catalog.enumerated()), id: \.element.id) { i, s in
                    ShelfView(shelf: s)
                        .id("catalog\(i)")
                }
                BottomSpacer()
            }
        }
        .scrollIndicators(.hidden)
        .onReceive(Router.shared.$scrollTarget) { t in
            guard let t else { return }
            withAnimation(Theme.spring) { proxy.scrollTo(t, anchor: .top) }
        }
        }
        .background(Theme.background)
        .refreshable { await store.awaitRefresh() }
        .onAppear { store.refreshIfNeeded() }
        .toolbar(.hidden, for: .navigationBar)
        .topFade()
        .sheet(isPresented: $editTaste) {
            OnboardingView(editing: true)
                .presentationBackground(Theme.background)
        }
    }

    private var header: some View {
        HStack(alignment: .bottom) {
            Text("Accueil")
                .font(.screenTitle)
                .foregroundStyle(Theme.text)
            Spacer()
            if store.refreshing && !store.isEmpty {
                ProgressView().tint(Theme.secondary).padding(.bottom, 10).transition(.opacity)
            }
            Button { Router.shared.showSettings = true } label: {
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
        .animation(.easeInOut, value: store.refreshing)
    }
}

/// « Meilleurs choix » comme Apple Music (iOS 26) : grande carte verticale, image en haut,
/// bandeau de la couleur de l'image en bas avec la légende (« Mix personnalisé ») puis le titre.
/// Pas de bouton lecture : toucher la carte lance le mix.
struct MixCard: View {
    let mix: Mix
    var caption: String = ""
    @State private var palette: Palette?

    static let width: CGFloat = 268
    static let height: CGFloat = 356

    var body: some View {
        let tint = palette?.base ?? Color(hex: 0x1A2230)
        Button {
            Player.shared.playMix(playlistId: mix.id, fallback: mix.seed)
        } label: {
            ZStack(alignment: .bottomLeading) {
                Artwork(url: mix.thumb, size: Self.height, radius: 0, icon: "")
                    .frame(width: Self.width, height: Self.height)
                LinearGradient(stops: [.init(color: tint.opacity(0), location: 0.5),
                                       .init(color: tint.opacity(0.9), location: 0.74),
                                       .init(color: tint, location: 1)],
                               startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 2) {
                    Text(caption)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                    Text(mix.title)
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(mix.subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(2)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            .overlay(alignment: .topTrailing) {
                Label("Onde", systemImage: "waveform")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .labelStyle(.titleAndIcon)
                    .padding(12)
                    .shadow(color: .black.opacity(0.3), radius: 4)
            }
            .frame(width: Self.width, height: Self.height)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressStyle(scale: 0.97))
        .contextMenu {
            Button { Player.shared.playMix(playlistId: mix.id, fallback: mix.seed, shuffled: true) } label: { Label("Lecture aléatoire", systemImage: "shuffle") }
            Button { Router.shared.go(.artist(mix.artistId)) } label: { Label("Voir l'artiste", systemImage: "music.microphone") }
        }
        .task(id: mix.thumb) {
            guard let u = mix.thumb else { return }
            if let p = ImagePipeline.shared.cachedPalette(u) { palette = p; return }
            let p = await ImagePipeline.shared.palette(u)
            withAnimation(.easeOut(duration: 0.5)) { palette = p }
        }
    }
}

/// « Écoutés récemment » : pochettes carrées des derniers titres joués (comme Apple Music).
private struct RecentlyPlayedShelf: View {
    @ObservedObject private var library = Library.shared
    var body: some View {
        let list = Array(library.history.prefix(15))
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "Écoutés récemment") { Router.shared.go(.history) }
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(list) { s in SongCard(song: s, siblings: list, width: 172) }
                    }
                }
                .contentMargins(.horizontal, Theme.gutter, for: .scrollContent)
                .scrollIndicators(.hidden)
            }
        }
    }
}
