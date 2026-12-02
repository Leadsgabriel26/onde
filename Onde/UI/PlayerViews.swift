import SwiftUI
import UIKit
import AVKit
import MediaPlayer

// MARK: - Mini-lecteur

struct MiniPlayer: View {
    let ns: Namespace.ID
    var compact = false
    @ObservedObject private var player = Player.shared
    @ObservedObject private var router = Router.shared
    @State private var dragX: CGFloat = 0

    var body: some View {
        if let s = player.current {
            HStack(spacing: 12) {
                Group {
                    if !router.playerExpanded {
                        Artwork(url: s.thumb, size: 44, radius: 8)
                            .matchedGeometryEffect(id: "artwork", in: ns)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 44, height: 44)
                .shadow(color: .black.opacity(0.3), radius: 6, y: 3)

                VStack(alignment: .leading, spacing: 1) {
                    Text(s.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(s.artistLine)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
                .id(s.id)
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                        removal: .move(edge: .leading).combined(with: .opacity)))
                .frame(maxWidth: .infinity, alignment: .leading)
                .offset(x: dragX * 0.4)

                Button {
                    player.toggle()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 21, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace.downUp))
                        .foregroundStyle(Theme.text)
                        .frame(width: 40, height: 44)
                }
                .buttonStyle(PressStyle(scale: 0.85))

                if !compact {
                    Button {
                        player.next()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .frame(width: 40, height: 44)
                    }
                    .buttonStyle(PressStyle(scale: 0.85))
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.leading, 8)
            .padding(.trailing, 6)
            .frame(height: compact ? 56 : 60)
            .background {
                if !router.playerExpanded {
                    RoundedRectangle(cornerRadius: 30, style: .continuous)
                        .fill(Color.clear)
                        .matchedGeometryEffect(id: "playerBackground", in: ns)
                }
            }
            .glass(RoundedRectangle(cornerRadius: 30, style: .continuous), tint: player.palette.base.opacity(0.35), interactive: true)
            .overlay(alignment: .bottom) { MiniProgress(clock: player.clock, color: player.accent) }
            .contentShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
            .onTapGesture { router.expandPlayer() }
            .gesture(
                DragGesture(minimumDistance: 14)
                    .onChanged { g in if abs(g.translation.width) > abs(g.translation.height) { dragX = g.translation.width } }
                    .onEnded { g in
                        if g.translation.height < -30 && abs(g.translation.height) > abs(g.translation.width) {
                            router.expandPlayer()
                        } else if g.translation.width < -60 {
                            withAnimation(Theme.spring) { player.next() }
                        } else if g.translation.width > 60 {
                            withAnimation(Theme.spring) { player.previous() }
                        }
                        withAnimation(Theme.bouncy) { dragX = 0 }
                    }
            )
            .animation(Theme.spring, value: s.id)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

private struct MiniProgress: View {
    @ObservedObject var clock: PlaybackClock
    let color: Color
    var body: some View {
        GeometryReader { g in
            Capsule()
                .fill(color.opacity(0.9))
                .frame(width: max(0, (g.size.width - 48) * clock.progress), height: 2)
                .offset(x: 24)
        }
        .frame(height: 2)
        .padding(.bottom, 1)
        .allowsHitTesting(false)
    }
}

// MARK: - Lecteur plein écran

struct NowPlayingView: View {
    let ns: Namespace.ID
    @ObservedObject private var player = Player.shared
    @ObservedObject private var router = Router.shared
    @State private var dragY: CGFloat = 0
    @State private var swipeX: CGFloat = 0
    /// Direction choisie au début du geste (vertical : fermer ; horizontal : titre suivant/précédent).
    @State private var dragAxis: Axis?
    @State private var contentShown = false

    var body: some View {
        GeometryReader { geo in
            let safe = geo.safeAreaInsets
            ZStack(alignment: .top) {
                PlayerBackground(palette: player.palette, animating: player.isPlaying)
                    .clipShape(RoundedRectangle(cornerRadius: dragY > 1 ? 40 : 0, style: .continuous))
                    .matchedGeometryEffect(id: "playerBackground", in: ns)
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    Capsule()
                        .fill(.white.opacity(0.35))
                        .frame(width: 38, height: 5)
                        .padding(.top, 8)
                        .padding(.bottom, 10)
                        .onTapGesture { router.collapsePlayer() }

                    if router.panel == .artwork {
                        Spacer(minLength: 0)
                        BigArtwork(ns: ns, width: geo.size.width - 56, swipe: swipeX)
                        Spacer(minLength: 0)
                        titleRow
                            .padding(.horizontal, 28)
                            .padding(.bottom, 18)
                            .opacity(contentShown ? 1 : 0)
                    } else {
                        compactHeader
                            .padding(.horizontal, 22)
                            .padding(.bottom, 6)
                        Group {
                            if router.panel == .lyrics {
                                LyricsPanel()
                            } else {
                                QueuePanel()
                            }
                        }
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                        .frame(maxHeight: .infinity)
                    }

                    VStack(spacing: 20) {
                        if player.current?.isLive == true {
                            LiveBar(buffering: player.isBuffering)
                        } else {
                            ScrubBar(clock: player.clock, accent: player.accent, buffering: player.isBuffering)
                        }
                        transport
                        VolumeBar()
                        bottomBar
                    }
                    .padding(.horizontal, 28)
                    .padding(.bottom, max(12, safe.bottom > 0 ? 4 : 16))
                    .opacity(contentShown ? 1 : 0)
                    .offset(y: contentShown ? 0 : 30)
                }
                .padding(.top, safe.top)
                .padding(.bottom, safe.bottom)
            }
            .ignoresSafeArea()
            .offset(y: dragY)
            .gesture(dismissDrag)
        }
        .onAppear {
            withAnimation(Theme.spring.delay(0.08)) { contentShown = true }
        }
    }

    /// Un seul geste pour tout le lecteur : la direction est fixée dès les premiers points,
    /// pour que glisser vers le bas ferme toujours (même en partant de la pochette).
    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { g in
                let t = g.translation
                if dragAxis == nil {
                    if abs(t.height) > abs(t.width) {
                        // Paroles / file : seul le haut de l'écran ferme (le reste fait défiler).
                        dragAxis = (router.panel != .artwork && g.startLocation.y > 220) ? nil : .vertical
                        if dragAxis == nil { return }
                    } else {
                        dragAxis = router.panel == .artwork ? .horizontal : nil
                        if dragAxis == nil { return }
                    }
                }
                switch dragAxis {
                case .vertical:
                    // Vers le haut : légère résistance ; vers le bas : suit le doigt.
                    dragY = t.height > 0 ? t.height : t.height / 8
                case .horizontal:
                    swipeX = t.width * 0.55
                case nil:
                    break
                }
            }
            .onEnded { g in
                let axis = dragAxis
                dragAxis = nil
                switch axis {
                case .vertical:
                    if g.translation.height > 120 || g.predictedEndTranslation.height > 320 {
                        // On garde le décalage : le lecteur part d'où le doigt l'a laissé.
                        withAnimation(Theme.hero) { router.playerExpanded = false }
                    } else {
                        withAnimation(Theme.bouncy) { dragY = 0 }
                    }
                case .horizontal:
                    let w = g.translation.width, pw = g.predictedEndTranslation.width
                    if w < -70 || pw < -220 {
                        player.next()
                    } else if w > 70 || pw > 220 {
                        player.previous()
                    }
                    withAnimation(Theme.bouncy) { swipeX = 0 }
                case nil:
                    break
                }
            }
    }

    private var titleRow: some View {
        HStack(alignment: .center, spacing: 12) {
            if let s = player.current {
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.title)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Button { Router.shared.goArtist(s) } label: {
                        Text(s.artistLine)
                            .font(.system(size: 20))
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                }
                .id(s.id)
                .transition(.opacity.combined(with: .offset(y: 6)))
                Spacer(minLength: 8)
                if !s.isLive {
                LikeButton(song: s)
                PlayerMenu(song: s) {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(.white.opacity(0.14), in: Circle())
                }
                }
            }
        }
        .animation(Theme.spring, value: player.current?.id)
    }

    private var compactHeader: some View {
        HStack(spacing: 14) {
            if let s = player.current {
                Artwork(url: s.thumb, size: 64, radius: 8)
                    .matchedGeometryEffect(id: "artwork", in: ns)
                    .frame(width: 64, height: 64)
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 5)
                    .onTapGesture { withAnimation(Theme.hero) { router.panel = .artwork } }
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.title).font(.system(size: 17, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                    Text(s.artistLine).font(.system(size: 15)).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
                }
                Spacer(minLength: 6)
                PlayerMenu(song: s) {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(.white.opacity(0.14), in: Circle())
                }
            }
        }
    }

    private var transport: some View {
        HStack {
            TransportButton(icon: "backward.fill", size: 30) { player.previous() }
            Spacer()
            Button {
                player.toggle()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 46, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace.downUp))
                    .foregroundStyle(.white)
                    .frame(width: 80, height: 80)
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle(scale: 0.84))
            Spacer()
            TransportButton(icon: "forward.fill", size: 30) { player.next() }
        }
        .padding(.horizontal, 22)
    }

    private var bottomBar: some View {
        HStack {
            PanelToggle(icon: "quote.bubble", activeIcon: "quote.bubble.fill", target: .lyrics)
            Spacer()
            DeferredAirPlay()
                .frame(width: 44, height: 44)
            Spacer()
            PanelToggle(icon: "list.bullet", activeIcon: "list.bullet", target: .queue)
        }
        .padding(.horizontal, 30)
    }
}

/// Grande pochette : pleine taille pendant la lecture, se réduit en pause (comme Apple Music).
private struct BigArtwork: View {
    let ns: Namespace.ID
    let width: CGFloat
    var swipe: CGFloat = 0
    @ObservedObject private var player = Player.shared

    var body: some View {
        let side = min(width, 380)
        Artwork(url: player.current?.thumb, size: side, radius: 12)
            .matchedGeometryEffect(id: "artwork", in: ns)
            .frame(width: side, height: side)
            .scaleEffect(player.isPlaying ? 1 : 0.8)
            .shadow(color: .black.opacity(player.isPlaying ? 0.45 : 0.25), radius: player.isPlaying ? 34 : 18, y: player.isPlaying ? 22 : 10)
            .offset(x: swipe)
            .animation(.spring(response: 0.5, dampingFraction: 0.82), value: player.isPlaying)
            .onTapGesture { player.toggle() }
    }
}

/// Étoile « Favori », comme dans Apple Music.
private struct LikeButton: View {
    let song: Song
    @ObservedObject private var library = Library.shared
    var body: some View {
        let on = library.isLiked(song)
        Button { library.toggleLike(song) } label: {
            Image(systemName: on ? "star.fill" : "star")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: on)
                .frame(width: 34, height: 34)
                .background(.white.opacity(0.14), in: Circle())
        }
        .buttonStyle(PressStyle(scale: 0.85))
    }
}

private struct TransportButton: View {
    let icon: String
    var size: CGFloat = 30
    let action: () -> Void
    @State private var bounce = 0

    var body: some View {
        Button {
            bounce += 1
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white)
                .symbolEffect(.bounce.down, value: bounce)
                .frame(width: 64, height: 64)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.82))
    }
}

private struct PanelToggle: View {
    let icon: String
    let activeIcon: String
    let target: Router.Panel
    @ObservedObject private var router = Router.shared

    var body: some View {
        let on = router.panel == target
        Button {
            withAnimation(Theme.hero) { router.panel = on ? .artwork : target }
        } label: {
            Image(systemName: on ? activeIcon : icon)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(on ? Color.black : .white.opacity(0.75))
                .frame(width: 44, height: 44)
                .background(on ? Color.white.opacity(0.92) : Color.clear, in: Circle())
                .animation(Theme.bouncy, value: on)
        }
        .buttonStyle(PressStyle(scale: 0.86))
    }
}

/// Le sélecteur AirPlay est coûteux à créer : on l'ajoute juste après l'ouverture du lecteur.
private struct DeferredAirPlay: View {
    @State private var ready = false
    var body: some View {
        ZStack {
            if ready {
                AirPlayButton().transition(.opacity)
            } else {
                Image(systemName: "airplay.audio")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            ready = true
        }
    }
}

private struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = UIColor.white.withAlphaComponent(0.75)
        v.activeTintColor = .white
        v.prioritizesVideoDevices = false
        return v
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// Barre de progression façon Apple : fine, s'épaissit sous le doigt.
/// Radio en direct : pas de barre de progression, une pastille « EN DIRECT » (comme Apple Music).
struct LiveBar: View {
    var buffering: Bool
    @State private var pulse = false

    var body: some View {
        VStack(spacing: 8) {
            Capsule().fill(.white.opacity(0.22)).frame(height: 7).frame(height: 20)
            HStack(spacing: 6) {
                Circle().fill(Color(hex: 0xFF3B30)).frame(width: 7, height: 7)
                    .opacity(pulse ? 0.35 : 1)
                Text(buffering ? "CONNEXION…" : "EN DIRECT")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever()) { pulse = true } }
    }
}

struct ScrubBar: View {
    @ObservedObject var clock: PlaybackClock
    var accent: Color
    var buffering: Bool
    @State private var drag: Double?
    @State private var pulse = false

    var body: some View {
        let value = drag ?? clock.progress
        VStack(spacing: 8) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(buffering ? (pulse ? 0.32 : 0.18) : 0.22))
                    Capsule().fill(.white.opacity(drag != nil ? 1 : 0.85))
                        .frame(width: max(drag != nil ? 10 : 7, g.size.width * value))
                }
                .frame(height: drag != nil ? 12 : 7)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { e in
                            withAnimation(Theme.snappy) { drag = max(0, min(1, e.location.x / max(1, g.size.width))) }
                        }
                        .onEnded { e in
                            let v = max(0, min(1, e.location.x / max(1, g.size.width)))
                            Player.shared.seek(to: v * clock.duration)
                            withAnimation(Theme.bouncy) { drag = nil }
                        }
                )
            }
            .frame(height: 20)
            .scaleEffect(x: drag != nil ? 1.03 : 1, y: 1)
            HStack {
                Text(formatTime(value * clock.duration))
                Spacer()
                Text("-" + formatTime(max(0, clock.duration - value * clock.duration)))
            }
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(drag != nil ? 0.9 : 0.55))
        }
        .animation(buffering ? .easeInOut(duration: 0.8).repeatForever() : .default, value: pulse)
        .onChange(of: buffering) { _, b in pulse = b }
    }
}

// MARK: - Fond animé aux couleurs de la pochette

struct PlayerBackground: View {
    let palette: Palette
    var animating: Bool

    var body: some View {
        ZStack {
            palette.base
            if #available(iOS 18.0, *) {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !animating)) { tl in
                    let t = tl.date.timeIntervalSinceReferenceDate
                    MeshGradient(width: 3, height: 3, points: Self.points(t), colors: palette.mesh, smoothsColors: true)
                }
            } else {
                BlobBackground(palette: palette, animating: animating)
            }
            LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.0), .black.opacity(0.35)], startPoint: .top, endPoint: .bottom)
        }
        .animation(.easeInOut(duration: 1.0), value: palette)
    }

    /// Points de la grille qui dérivent lentement (bords fixes sur leur axe).
    static func points(_ t: Double) -> [SIMD2<Float>] {
        func w(_ speed: Double, _ phase: Double, _ amp: Double) -> Float { Float(sin(t * speed + phase) * amp) }
        return [
            [0, 0], [0.5 + w(0.21, 0, 0.18), 0], [1, 0],
            [0, 0.5 + w(0.17, 1.3, 0.16)], [0.5 + w(0.23, 2.1, 0.17), 0.5 + w(0.19, 0.4, 0.17)], [1, 0.5 + w(0.15, 2.7, 0.16)],
            [0, 1], [0.5 + w(0.18, 3.6, 0.18), 1], [1, 1],
        ]
    }
}

/// Repli iOS 17 : taches de couleur floues qui dérivent.
private struct BlobBackground: View {
    let palette: Palette
    var animating: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !animating)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            GeometryReader { g in
                ZStack {
                    ForEach(0..<4, id: \.self) { i in
                        Circle()
                            .fill(palette.mesh[[0, 2, 4, 7][i]])
                            .frame(width: g.size.width * 1.1)
                            .offset(x: CGFloat(sin(t * 0.2 + Double(i) * 1.7)) * g.size.width * 0.3,
                                    y: CGFloat(cos(t * 0.17 + Double(i) * 2.3)) * g.size.height * 0.3)
                    }
                }
                .frame(width: g.size.width, height: g.size.height)
                .blur(radius: 70)
            }
        }
    }
}

// MARK: - Paroles synchronisées

struct LyricsPanel: View {
    @ObservedObject private var player = Player.shared
    @State private var result: LyricsResult?
    @State private var loadedFor: String?

    var body: some View {
        Group {
            switch result {
            case .none:
                ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .some(.synced(let lines)):
                LyricsFollower(lines: lines, clock: player.clock)
            case .some(.plain(let text)):
                ScrollView {
                    Text(text)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineSpacing(6)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.hidden)
                .mask(fadeMask)
            case .some(.instrumental):
                empty("Instrumental", icon: "pianokeys")
            case .some(.notFound):
                empty("Pas de paroles pour ce titre", icon: "quote.bubble")
            }
        }
        .task(id: player.current?.id) {
            guard let s = player.current else { return }
            if loadedFor != s.id {
                result = await LyricsService.shared.cached(s.id)
            }
            if result == nil { result = await LyricsService.shared.lyrics(for: s) }
            loadedFor = s.id
            if case .none = result { result = .notFound }
        }
        .onChange(of: player.current?.id) { _, _ in result = nil }
    }

    private var fadeMask: some View {
        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.06),
                               .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                       startPoint: .top, endPoint: .bottom)
    }

    private func empty(_ t: String, icon: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 38, weight: .semibold)).foregroundStyle(.white.opacity(0.45))
            Text(t).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Suit l'horloge et ne redessine les lignes que quand la ligne courante change.
private struct LyricsFollower: View {
    let lines: [LyricLine]
    @ObservedObject var clock: PlaybackClock

    var body: some View {
        let t = clock.position + 0.3
        let cur = lines.lastIndex(where: { $0.time <= t }) ?? -1
        LyricsLines(lines: lines, current: cur).equatable()
    }
}

private struct LyricsLines: View, Equatable {
    let lines: [LyricLine]
    let current: Int
    @State private var userScrollAt = Date.distantPast

    static func == (a: Self, b: Self) -> Bool { a.current == b.current && a.lines.count == b.lines.count && a.lines.first?.id == b.lines.first?.id }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    Color.clear.frame(height: 40)
                    ForEach(lines) { l in
                        let d = l.id - current
                        let end = l.id + 1 < lines.count ? lines[l.id + 1].time : l.time + 5
                        LyricLineView(line: l, end: end, active: d == 0, distance: d)
                            .id(l.id)
                            .onTapGesture {
                                Player.shared.seek(to: l.time)
                                Player.shared.play()
                            }
                    }
                    Text("Paroles : LRCLIB")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.4))
                        .padding(.top, 10)
                    Color.clear.frame(height: 320)
                }
                .padding(.horizontal, 28)
            }
            .scrollIndicators(.hidden)
            .simultaneousGesture(DragGesture().onChanged { _ in userScrollAt = Date() })
            .onAppear {
                if current >= 0 { proxy.scrollTo(current, anchor: UnitPoint(x: 0, y: 0.25)) }
            }
            .onChange(of: current) { _, c in
                guard c >= 0, Date().timeIntervalSince(userScrollAt) > 3.5 else { return }
                withAnimation(.spring(response: 0.75, dampingFraction: 0.92)) {
                    proxy.scrollTo(c, anchor: UnitPoint(x: 0, y: 0.25))
                }
            }
            .mask(
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                                       .init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            )
        }
    }
}

private struct LyricLineView: View {
    let line: LyricLine
    let end: Double
    let active: Bool
    let distance: Int

    var body: some View {
        Group {
            if line.text.isEmpty {
                InterludeDots(active: active)
            } else if active {
                KaraokeText(text: line.text, start: line.time, end: end)
            } else {
                Text(line.text)
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(.white.opacity(0.32))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .scaleEffect(active ? 1 : 0.94, anchor: .leading)
        .blur(radius: active || abs(distance) > 3 ? 0 : Double(abs(distance)) * 0.7)
        .opacity(abs(distance) > 3 ? 0.75 : 1)
        .animation(.spring(response: 0.6, dampingFraction: 0.85), value: active)
    }
}

/// Ligne en cours : les mots s'allument un à un, au rythme de la ligne (comme Apple Music).
/// LRCLIB ne donne que le début de chaque ligne : la place de chaque mot est estimée
/// d'après sa longueur dans le temps de la ligne.
private struct KaraokeText: View {
    let text: String
    let start: Double
    let end: Double

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24)) { _ in
            let t = Player.shared.preciseTime + 0.12
            words(at: t)
                .font(.system(size: 30, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func words(at t: Double) -> Text {
        let ws = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let total = max(1, ws.reduce(0) { $0 + $1.count + 1 })
        let span = max(0.6, min(end - start, 10)) * 0.9
        var out = Text("")
        var acc = 0
        for (i, w) in ws.enumerated() {
            let ws0 = start + Double(acc) / Double(total) * span
            let ws1 = start + Double(acc + w.count + 1) / Double(total) * span
            acc += w.count + 1
            // Le mot passe progressivement de gris à blanc pendant qu'il est chanté.
            let k = min(1, max(0, (t - ws0) / max(0.08, ws1 - ws0)))
            out = out + Text((i > 0 ? " " : "") + w).foregroundColor(.white.opacity(0.32 + 0.68 * k))
        }
        return out
    }
}

private struct InterludeDots: View {
    let active: Bool
    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(.white.opacity(active ? 0.95 : 0.3))
                    .frame(width: 12, height: 12)
                    .phaseAnimator(active ? [false, true] : [false]) { c, p in
                        c.scaleEffect(p ? 1.25 : 0.85)
                    } animation: { _ in .easeInOut(duration: 0.7).delay(Double(i) * 0.18) }
            }
        }
        .padding(.vertical, 6)
    }
}

// MARK: - File d'attente (réorganisable)

struct QueuePanel: View {
    @ObservedObject private var player = Player.shared
    @AppStorage(Player.automixKey) private var automix = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Comme Apple Music : aléatoire, répéter, lecture auto, AutoMix — quatre boutons larges.
            HStack(spacing: 10) {
                QueueToggle(icon: "shuffle", on: player.shuffle) { player.toggleShuffle() }
                QueueToggle(icon: player.repeatMode == .one ? "repeat.1" : "repeat", on: player.repeatMode != .off) { player.cycleRepeat() }
                QueueToggle(icon: "infinity", on: player.autoplay) { player.autoplay.toggle() }
                QueueToggle(icon: "arrow.trianglehead.merge", on: automix) { automix.toggle() }
            }
            .padding(.horizontal, 22)

            if player.upNext.isEmpty {
                Spacer()
                Text(player.autoplay ? "La lecture auto ajoutera des titres similaires." : "La file d'attente ne comporte aucune musique.")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 30)
                Spacer()
            } else {
            VStack(alignment: .leading, spacing: 1) {
                Text("À suivre").font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                if player.autoplay {
                    Text("Lecture auto activée").font(.system(size: 13)).foregroundStyle(.white.opacity(0.55))
                }
            }
            .padding(.horizontal, 22)

            List {
                ForEach(Array(player.upNext.enumerated()), id: \.offset) { i, s in
                    Button {
                        player.jump(to: player.index + 1 + i)
                    } label: {
                        HStack(spacing: 12) {
                            Artwork(url: s.thumb, size: 44, radius: 6).frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title).font(.system(size: 15, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                                Text(s.artistLine).font(.system(size: 13)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                    .listRowSeparatorTint(.white.opacity(0.1))
                    .listRowInsets(EdgeInsets(top: 6, leading: 22, bottom: 6, trailing: 14))
                    // Comme Apple Music : pas de « − » rouge, seulement les poignées ≡ pour réordonner ;
                    // on retire un titre par appui long.
                    .deleteDisabled(true)
                    .contextMenu {
                        Button { player.jump(to: player.index + 1 + i) } label: { Label("Lire maintenant", systemImage: "play") }
                        Button { player.moveUpNext(from: IndexSet(integer: i), to: 0) } label: { Label("Lire ensuite", systemImage: "text.line.first.and.arrowtriangle.forward") }
                        Divider()
                        Button(role: .destructive) { player.removeUpNext(at: IndexSet(integer: i)) } label: { Label("Supprimer de la file", systemImage: "minus.circle") }
                    }
                }
                .onMove { from, to in
                    player.moveUpNext(from: from, to: to)
                }
                .onDelete { player.removeUpNext(at: $0) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(.active))
            .tint(.white)
            .mask(
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            )
            }
        }
        .padding(.top, 8)
    }
}

private struct QueueToggle: View {
    let icon: String
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button {
            withAnimation(.easeOut(duration: 0.2)) { action() }
        } label: {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(on ? Color.black.opacity(0.75) : .white.opacity(0.85))
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(on ? Color.white.opacity(0.75) : Color.white.opacity(0.14), in: Capsule())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(PressStyle(scale: 0.88))
    }
}


/// Volume de l'iPhone (comme Apple Music) : réglette système, sans le bouton AirPlay intégré.
private struct VolumeBar: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
            SystemVolume()
                .frame(height: 34)
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
        }
        .padding(.horizontal, 6)
    }
}

private struct SystemVolume: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: .zero)
        v.showsVolumeSlider = true
        if let slider = v.subviews.compactMap({ $0 as? UISlider }).first {
            slider.minimumTrackTintColor = .white
            slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.25)
            let r = UIGraphicsImageRenderer(size: CGSize(width: 14, height: 14))
            let thumb = r.image { ctx in
                UIColor.white.setFill()
                ctx.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: 14, height: 14))
            }
            slider.setThumbImage(thumb, for: .normal)
        }
        return v
    }
    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}

/// ⋯ du lecteur : les options du titre, plus le minuteur de sommeil (Apple n'a que 3 boutons en bas).
private struct PlayerMenu<MenuLabel: View>: View {
    let song: Song
    @ViewBuilder var label: () -> MenuLabel
    @ObservedObject private var player = Player.shared
    var body: some View {
        Menu {
            SongMenuItems(song: song)
            Divider()
            Menu {
                ForEach([15, 30, 45, 60], id: \.self) { m in
                    Button("\(m) minutes") { player.setSleepTimer(minutes: m) }
                }
                Button("Fin du titre") { player.setSleepAtEndOfTrack() }
                if player.sleepAt != nil || player.sleepEndOfTrack {
                    Button("Désactiver", role: .destructive) { player.setSleepTimer(minutes: nil) }
                }
            } label: {
                if let at = player.sleepAt {
                    Label("Minuteur : fin à \(at.formatted(date: .omitted, time: .shortened))", systemImage: "moon.zzz.fill")
                } else if player.sleepEndOfTrack {
                    Label("Minuteur : fin du titre", systemImage: "moon.zzz.fill")
                } else {
                    Label("Minuteur de sommeil", systemImage: "moon.zzz")
                }
            }
        } label: { label() }
    }
}
