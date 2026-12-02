import SwiftUI

/// Onglet Radio, comme Apple Music : de vraies radios en direct (NRJ, Skyrock, Chérie FM…),
/// rangées par style, puis les stations Onde construites autour de tes artistes.
struct RadioView: View {
    @ObservedObject private var store = HomeStore.shared
    @ObservedObject private var taste = Taste.shared

    struct OndeStation: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let image: URL?
        let play: () -> Void
    }

    /// Stations Onde : tes mix d'artistes, puis des artistes proches.
    private var ondeStations: [OndeStation] {
        var out: [OndeStation] = []
        var seen = Set<String>()
        for m in store.feed.mixes where seen.insert(m.artistId).inserted {
            out.append(OndeStation(id: m.id, title: "Station \(m.title)", subtitle: m.subtitle, image: m.thumb,
                                   play: { Player.shared.playMix(playlistId: m.id, fallback: m.seed) }))
        }
        for a in (taste.profile.artists + store.feed.similar.filter { $0.kind == .artist }) where seen.insert(a.id).inserted {
            out.append(OndeStation(id: a.id, title: "Station \(a.title)", subtitle: "Basée sur \(a.title)", image: a.thumb,
                                   play: { RadioStations.playArtist(id: a.id) }))
        }
        return out
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 34) {
                Text("Radio")
                    .font(.screenTitle)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, Theme.gutter)
                    .padding(.top, 12)
                    .tracksScroll()

                // En tête : grandes cartes des radios les plus écoutées.
                if let top = LiveRadio.sections.first {
                    let list = top.stations.compactMap { LiveRadio.station($0) }
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: "En direct")
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 12) {
                                ForEach(list) { st in LiveHeroCard(station: st, list: list) }
                            }
                            .scrollTargetLayout()
                        }
                        .contentMargins(.horizontal, Theme.gutter, for: .scrollContent)
                        .scrollTargetBehavior(.viewAligned)
                        .scrollIndicators(.hidden)
                    }
                }

                ForEach(Array(LiveRadio.sections.dropFirst().enumerated()), id: \.element.id) { i, sec in
                    let list = sec.stations.compactMap { LiveRadio.station($0) }
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: sec.title)
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(list) { st in LiveTile(station: st, list: list) }
                            }
                            .scrollTargetLayout()
                        }
                        .contentMargins(.horizontal, Theme.gutter, for: .scrollContent)
                        .scrollTargetBehavior(.viewAligned)
                        .scrollIndicators(.hidden)
                    }
                }

                let onde = ondeStations
                if !onde.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: "Stations Onde pour toi")
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(onde) { o in
                                    StationTile(title: o.title, subtitle: o.subtitle, image: o.image, action: o.play)
                                }
                            }
                            .scrollTargetLayout()
                        }
                        .contentMargins(.horizontal, Theme.gutter, for: .scrollContent)
                        .scrollTargetBehavior(.viewAligned)
                        .scrollIndicators(.hidden)
                    }
                }

                BottomSpacer()
            }
        }
        .scrollIndicators(.hidden)
        .background(Theme.background)
        .onAppear { store.refreshIfNeeded() }
        .toolbar(.hidden, for: .navigationBar)
        .topFade()
    }
}

/// Lancement d'une radio : la liste de la rangée devient la file (⏭ passe à la radio suivante).
@MainActor
enum LiveLauncher {
    static func play(_ st: LiveStation, in list: [LiveStation]) {
        let songs = list.map(\.song)
        let i = list.firstIndex(of: st) ?? 0
        Player.shared.play(songs, at: i)
    }
}

/// Lancement des stations Onde (radio d'artiste YouTube Music : l'artiste et des artistes proches, sans fin).
@MainActor
enum RadioStations {
    static func playArtist(id: String) {
        // Station déjà connue (mix de l'accueil) : démarrage instantané.
        if let m = HomeStore.shared.feed.mixes.first(where: { $0.artistId == id }) {
            Player.shared.playMix(playlistId: m.id, fallback: m.seed)
            return
        }
        Task {
            let page: ArtistPage?
            if let c = await API.cachedArtist(id) { page = c } else { page = try? await API.shared.artist(id) }
            guard let page else { Metrics.log("station indisponible"); return }
            if let rid = page.radioId {
                Player.shared.playMix(playlistId: rid, fallback: Array(page.songs.prefix(5)))
            } else if let s = page.songs.first {
                Player.shared.startRadio(from: s)
            } else {
                Metrics.log("station indisponible")
            }
        }
    }
}

/// Grande carte d'une radio en direct.
private struct LiveHeroCard: View {
    let station: LiveStation
    let list: [LiveStation]
    private let w: CGFloat = 268

    var body: some View {
        Button { LiveLauncher.play(station, in: list) } label: {
            VStack(alignment: .leading, spacing: 8) {
                Artwork(url: station.song.thumb, size: w, radius: 12, icon: "")
                    .frame(width: w, height: w)
                    .overlay(alignment: .topLeading) { LiveBadge().padding(12) }
                    .overlay(alignment: .bottomTrailing) { NowPlayingBadge(songId: station.songId) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(station.name)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(station.tagline)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
            }
            .frame(width: w, alignment: .leading)
        }
        .buttonStyle(PressStyle(scale: 0.97))
    }
}

/// Tuile d'une radio en direct dans une rangée.
private struct LiveTile: View {
    let station: LiveStation
    let list: [LiveStation]
    private let size: CGFloat = 150

    var body: some View {
        Button { LiveLauncher.play(station, in: list) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Artwork(url: station.song.thumb, size: size, radius: 8, icon: "")
                    .frame(width: size, height: size)
                    .overlay(alignment: .bottomTrailing) { NowPlayingBadge(songId: station.songId) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(station.name)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(station.tagline)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
            }
            .frame(width: size, alignment: .leading)
        }
        .buttonStyle(PressStyle())
    }
}

/// Pastille rouge « EN DIRECT ».
private struct LiveBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(.white).frame(width: 5, height: 5)
            Text("EN DIRECT").font(.system(size: 10.5, weight: .heavy))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .frame(height: 20)
        .background(Color(hex: 0xFF3B30), in: Capsule())
    }
}

/// Station Onde : image carrée avec le symbole radio, puis le nom.
private struct StationTile: View {
    let title: String
    let subtitle: String
    let image: URL?
    let action: () -> Void

    private let size: CGFloat = 150

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Artwork(url: image, size: size, radius: 8, icon: "music.microphone")
                    .frame(width: size, height: size)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(.black.opacity(0.45), in: Circle())
                            .padding(7)
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
            }
            .frame(width: size, alignment: .leading)
        }
        .buttonStyle(PressStyle())
    }
}
