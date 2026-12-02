import SwiftUI
import UIKit

struct RootView: View {
    @ObservedObject private var router = Router.shared
    @ObservedObject private var taste = Taste.shared
    private var library: Library { Library.shared }
    @State private var newPlaylist: [Song]?
    @Namespace private var ns
    @State private var newPlaylistName = ""

    var body: some View {
        ZStack(alignment: .bottom) {
            Theme.background.ignoresSafeArea()

            if UI.native {
                // iOS 26 : barre d'onglets en verre (comme Apple Music), recherche en bas, mini-lecteur accroché.
                if #available(iOS 26.1, *) { NativeTabs() }
            } else {
                tabStack(.home, path: $router.homePath) { HomeView() }
                tabStack(.radio, path: $router.radioPath) { RadioView() }
                tabStack(.search, path: $router.searchPath) { SearchView() }
                tabStack(.library, path: $router.libraryPath) { LibraryView() }

                // Bas d'écran : mini-lecteur + onglets, réduits sur une ligne quand on fait défiler vers le bas.
                BottomChrome(ns: ns)
            }

            ToastLayer().zIndex(4)

            if router.playerExpanded {
                NowPlayingView(ns: ns)
                    .zIndex(2)
                    .transition(UI.native
                                ? .move(edge: .bottom)
                                : .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.18)),
                                              removal: .opacity.animation(.easeIn(duration: 0.22).delay(0.1))))
            }

            if !taste.profile.completed {
                OnboardingView(editing: false)
                    .zIndex(3)
                    .transition(.opacity.combined(with: .scale(scale: 1.04)))
            }
        }
        .tint(Theme.brand)
        .animation(.easeInOut(duration: 0.45), value: taste.profile.completed)
        .onAppear {
            Metrics.log("premier écran affiché \(Metrics.sinceProcessStart()) ms après le démarrage du processus (contenu \(HomeStore.shared.isEmpty ? "vide" : "déjà en cache"))")
        }
        .onChange(of: router.playerExpanded) { _, open in
            if !open { router.panel = .artwork }
        }
        .onReceive(Library.shared.$newPlaylistFor) { newPlaylist = $0 }
        .alert("Nouvelle playlist", isPresented: Binding(get: { newPlaylist != nil }, set: { if !$0 { library.newPlaylistFor = nil } })) {
            TextField("Nom de la playlist", text: $newPlaylistName)
            Button("Créer") {
                library.create(name: newPlaylistName, songs: newPlaylist ?? [])
                newPlaylistName = ""
                library.newPlaylistFor = nil
            }
            Button("Annuler", role: .cancel) { newPlaylistName = ""; library.newPlaylistFor = nil }
        } message: {
            if let s = newPlaylist?.first { Text("« \(s.title) » y sera ajouté.") }
        }
        .sheet(isPresented: $router.showSettings) {
            SettingsView().presentationBackground(Theme.background)
        }
    }

    private func tabStack<Content: View>(_ tab: Router.Tab, path: Binding<NavigationPath>, @ViewBuilder root: () -> Content) -> some View {
        NavigationStack(path: path) {
            root().navigationDestination(for: Route.self) { RouteDestination(route: $0) }
        }
        .opacity(router.tab == tab ? 1 : 0)
        .allowsHitTesting(router.tab == tab)
    }
}

/// Bas d'écran autonome : ne redessine que lui quand la barre se réduit ou qu'un titre apparaît.
private struct BottomChrome: View {
    let ns: Namespace.ID
    @ObservedObject private var chrome = ChromeState.shared
    @ObservedObject private var now = Player.shared.now

    var body: some View {
        ChromeLayout(compact: chrome.compact, hasPlayer: now.hasCurrent) {
            MiniPlayer(ns: ns, compact: chrome.compact)
            TabBar(compact: chrome.compact)
        }
        .padding(.bottom, 2)
        .background(alignment: .bottom) {
            LinearGradient(colors: [Theme.background.opacity(0), Theme.background.opacity(0.85), Theme.background],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: chrome.compact ? 90 : (now.hasCurrent ? 180 : 110))
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
        .ignoresSafeArea(.keyboard)
        .animation(Theme.spring, value: now.hasCurrent)
    }
}

/// Message de confirmation en haut de l'écran.
private struct ToastLayer: View {
    @State private var toast: String?
    var body: some View {
        VStack {
            if let t = toast {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.brand)
                    Text(t).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                }
                .padding(.horizontal, 16)
                .frame(height: 42)
                .glass(Capsule())
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer()
        }
        .allowsHitTesting(false)
        .onReceive(Library.shared.$toast) { t in withAnimation(Theme.bouncy) { toast = t } }
    }
}

/// Place le mini-lecteur au-dessus des onglets, ou les deux sur une ligne (onglet à gauche) en mode réduit.
struct ChromeLayout: Layout {
    var compact: Bool
    var hasPlayer: Bool
    var spacing: CGFloat = 10
    var side: CGFloat = 14
    var pill: CGFloat = 56

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 390
        guard subviews.count == 2 else { return .zero }
        let tabH = subviews[1].sizeThatFits(ProposedViewSize(width: compact ? pill : w, height: nil)).height
        let miniH = hasPlayer ? subviews[0].sizeThatFits(ProposedViewSize(width: w - side * 2, height: nil)).height : 0
        if compact { return CGSize(width: w, height: max(tabH, miniH)) }
        return CGSize(width: w, height: miniH + (hasPlayer ? spacing : 0) + tabH)
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let mini = subviews[0], tab = subviews[1]
        if compact {
            let tabSize = tab.sizeThatFits(ProposedViewSize(width: pill, height: nil))
            tab.place(at: CGPoint(x: b.minX + side, y: b.maxY - tabSize.height), proposal: ProposedViewSize(width: pill, height: tabSize.height))
            let mw = b.width - side * 2 - pill - spacing
            let mh = mini.sizeThatFits(ProposedViewSize(width: mw, height: nil)).height
            mini.place(at: CGPoint(x: b.minX + side + pill + spacing, y: b.maxY - max(mh, tabSize.height) + (max(mh, tabSize.height) - mh) / 2),
                       proposal: ProposedViewSize(width: mw, height: mh))
        } else {
            let tabH = tab.sizeThatFits(ProposedViewSize(width: b.width, height: nil)).height
            tab.place(at: CGPoint(x: b.minX, y: b.maxY - tabH), proposal: ProposedViewSize(width: b.width, height: tabH))
            let mw = b.width - side * 2
            let mh = mini.sizeThatFits(ProposedViewSize(width: mw, height: nil)).height
            mini.place(at: CGPoint(x: b.minX + side, y: b.maxY - tabH - spacing - mh), proposal: ProposedViewSize(width: mw, height: mh))
        }
    }
}

struct TabBar: View {
    var compact = false
    @ObservedObject private var router = Router.shared
    @Namespace private var tabNS

    private let items: [(Router.Tab, String, String)] = [
        (.home, "Accueil", "house.fill"),
        (.radio, "Radio", "dot.radiowaves.left.and.right"),
        (.search, "Rechercher", "magnifyingglass"),
        (.library, "Bibliothèque", "square.stack.fill"),
    ]

    var body: some View {
        if compact {
            // Pastille : l'onglet courant ; un appui rouvre la barre complète.
            let cur = items.first { $0.0 == router.tab } ?? items[0]
            Button {
                router.setCompact(false)
            } label: {
                Image(systemName: cur.2)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Theme.brand)
                    .frame(width: 56, height: 56)
                    .glass(Circle(), interactive: true)
            }
            .buttonStyle(PressStyle(scale: 0.9))
            .transition(.scale.combined(with: .opacity))
        } else {
            HStack(spacing: 2) {
                ForEach(items, id: \.0) { it in item(it.0, title: it.1, icon: it.2) }
            }
            .padding(5)
            .glass(Capsule())
            .padding(.horizontal, 30)
            .transition(.scale(scale: 0.6, anchor: .bottomLeading).combined(with: .opacity))
        }
    }

    private func item(_ tab: Router.Tab, title: String, icon: String) -> some View {
        let on = router.tab == tab
        return Button {
            if on {
                // second appui : retour en haut de la pile
                withAnimation(Theme.spring) {
                    switch tab {
                    case .home: router.homePath = NavigationPath()
                    case .search: router.searchPath = NavigationPath()
                    case .library: router.libraryPath = NavigationPath()
                    case .radio: router.radioPath = NavigationPath()
                    }
                }
            }
            withAnimation(Theme.bouncy) { router.tab = tab }
        } label: {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .symbolEffect(.bounce, value: on)
                    .frame(height: 22)
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(on ? Theme.brand : Theme.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background {
                if on {
                    Capsule()
                        .fill(.white.opacity(0.1))
                        .matchedGeometryEffect(id: "tabSelection", in: tabNS)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle(scale: 0.92))
    }
}

/// Choix de l'interface : barre native iOS 26 (verre liquide) ou barre maison (iOS 17–25).
enum UI {
    static let native: Bool = {
        if #available(iOS 26.1, *) { return true }
        return false
    }()
}

/// Onglets natifs d'iOS 26, comme Apple Music : Accueil, Ma musique, et la recherche à part,
/// qui devient un champ en bas de l'écran. La barre se réduit en faisant défiler ;
/// le mini-lecteur est accroché au-dessus (ou à côté quand elle est réduite).
@available(iOS 26.1, *)
private struct NativeTabs: View {
    @ObservedObject private var router = Router.shared
    @ObservedObject private var now = Player.shared.now

    var body: some View {
        TabView(selection: $router.tab) {
            Tab("Accueil", systemImage: "house.fill", value: Router.Tab.home) {
                NavigationStack(path: $router.homePath) {
                    HomeView().navigationDestination(for: Route.self) { RouteDestination(route: $0) }
                }
            }
            Tab("Radio", systemImage: "dot.radiowaves.left.and.right", value: Router.Tab.radio) {
                NavigationStack(path: $router.radioPath) {
                    RadioView().navigationDestination(for: Route.self) { RouteDestination(route: $0) }
                }
            }
            Tab("Bibliothèque", systemImage: "square.stack.fill", value: Router.Tab.library) {
                NavigationStack(path: $router.libraryPath) {
                    LibraryView().navigationDestination(for: Route.self) { RouteDestination(route: $0) }
                }
            }
            Tab(value: Router.Tab.search, role: .search) {
                NavigationStack(path: $router.searchPath) {
                    SearchView().navigationDestination(for: Route.self) { RouteDestination(route: $0) }
                }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: now.hasCurrent) { AccessoryPlayer() }
    }
}

/// Mini-lecteur dans la barre du bas (verre fourni par le système).
@available(iOS 26.1, *)
private struct AccessoryPlayer: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @ObservedObject private var player = Player.shared
    @State private var dragX: CGFloat = 0

    var body: some View {
        let inline = placement == .inline
        HStack(spacing: 10) {
            if let s = player.current {
                // Comme Apple Music : pochette arrondie, titre sur une ligne, artiste en gris dessous.
                Artwork(url: s.thumb, size: inline ? 30 : 38, radius: inline ? 6 : 8)
                    .frame(width: inline ? 30 : 38, height: inline ? 30 : 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.title)
                        .font(.system(size: 14, weight: .medium))
                        .lineLimit(1)
                    if !inline {
                        Text(s.artistLine)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .id(s.id)
                .transition(.opacity)
                .frame(maxWidth: .infinity, alignment: .leading)
                .offset(x: dragX * 0.4)
                Button {
                    player.toggle()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 21, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                if !inline {
                    Button {
                        player.next()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.leading, inline ? 10 : 8)
        .padding(.trailing, 10)
        .contentShape(Rectangle())
        .onTapGesture { Router.shared.expandPlayer() }
        .gesture(
            DragGesture(minimumDistance: 14)
                .onChanged { g in if abs(g.translation.width) > abs(g.translation.height) { dragX = g.translation.width } }
                .onEnded { g in
                    if g.translation.height < -30 && abs(g.translation.height) > abs(g.translation.width) {
                        Router.shared.expandPlayer()
                    } else if g.translation.width < -60 {
                        player.next()
                    } else if g.translation.width > 60 {
                        player.previous()
                    }
                    withAnimation(Theme.bouncy) { dragX = 0 }
                }
        )
        .animation(Theme.spring, value: player.current?.id)
    }
}
