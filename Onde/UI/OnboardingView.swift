import SwiftUI

/// Premier lancement (et « Modifier mes goûts ») : styles puis artistes.
struct OnboardingView: View {
    let editing: Bool
    @Environment(\.dismiss) private var dismiss

    enum Step: Int { case welcome, genres, artists }
    @State private var step: Step
    @State private var genres: [String]
    @State private var selected: [Item]
    @State private var pool: [Item] = []
    @State private var loadingPool = false
    @State private var query = ""
    @State private var results: [Item] = []
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?
    @State private var expanded = Set<String>()
    @State private var poolGenres: [String] = []
    @FocusState private var searchFocused: Bool

    init(editing: Bool) {
        self.editing = editing
        let p = Taste.shared.profile
        _step = State(initialValue: editing ? .genres : .welcome)
        _genres = State(initialValue: p.genres)
        _selected = State(initialValue: p.artists)
        #if DEBUG
        if let g = ProcessInfo.processInfo.environment["ONDE_ONBOARD_GENRES"] {
            _genres = State(initialValue: g.split(separator: ",").map(String.init))
        }
        if let s = ProcessInfo.processInfo.environment["ONDE_ONBOARD_STEP"], let i = Int(s), let st = Step(rawValue: i) {
            _step = State(initialValue: st)
        }
        #endif
    }

    private var palette: Palette {
        let hues = genres.compactMap { id in Genre.all.first { $0.id == id }?.hue }
        let base: [Double] = hues.isEmpty ? [0.47, 0.55, 0.62] : hues
        let mesh = (0..<9).map { i -> Color in
            let h = base[i % base.count]
            let b = [0.32, 0.22, 0.4, 0.18, 0.3, 0.2, 0.12, 0.24, 0.1][i]
            return Color(hue: h, saturation: 0.75, brightness: b)
        }
        return Palette(mesh: mesh, accent: Theme.brand, base: Color(hue: base[0], saturation: 0.6, brightness: 0.1))
    }

    var body: some View {
        ZStack {
            PlayerBackground(palette: palette, animating: true)
                .ignoresSafeArea()
                .animation(.easeInOut(duration: 1.2), value: genres)

            switch step {
            case .welcome: welcome.transition(.asymmetric(insertion: .opacity, removal: .move(edge: .leading).combined(with: .opacity)))
            case .genres: genreStep.transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .move(edge: .leading).combined(with: .opacity)))
            case .artists: artistStep.transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: Bienvenue

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 0) {
            FloatingBubbles()
                .frame(height: 340)
                .padding(.top, 30)
            Spacer(minLength: 10)
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .font(.system(size: 20, weight: .heavy))
                Text("onde").font(.brand(26))
            }
            .foregroundStyle(Theme.brandGradient)
            Text("Qu'est-ce que\ntu écoutes ?")
                .font(.system(size: 42, weight: .heavy))
                .foregroundStyle(.white)
                .padding(.top, 10)
            Text("Choisis tes styles et tes artistes : Onde compose tes mix, tes radios et tes nouveautés.")
                .font(.system(size: 17))
                .foregroundStyle(.white.opacity(0.7))
                .padding(.top, 10)
            Spacer(minLength: 24)
            Button {
                withAnimation(Theme.hero) { step = .genres }
            } label: {
                Text("C'est parti")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .frame(height: 56)
                    .background(.white, in: Capsule())
            }
            .buttonStyle(PressStyle())
            Button("Plus tard") {
                Taste.shared.skip()
                HomeStore.shared.refresh()
            }
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(.white.opacity(0.6))
            .frame(maxWidth: .infinity)
            .padding(.top, 14)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 20)
    }

    // MARK: Styles

    private var genreStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            stepHeader(index: 0, title: "Tes styles", subtitle: "Choisis tout ce qui te parle. Un seul suffit.")
            ScrollView {
                FlowLayout(spacing: 10) {
                    ForEach(Array(Genre.all.enumerated()), id: \.element.id) { i, g in
                        GenreBubble(genre: g, on: genres.contains(g.id), index: i) {
                            withAnimation(Theme.bouncy) {
                                if let k = genres.firstIndex(of: g.id) { genres.remove(at: k) } else { genres.append(g.id) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
            }
            .scrollIndicators(.hidden)
            bottomBar(title: genres.isEmpty ? "Choisis un style" : "Continuer", count: genres.count, enabled: !genres.isEmpty) {
                withAnimation(Theme.hero) { step = .artists }
            }
        }
    }

    // MARK: Artistes

    private var artistStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            stepHeader(index: 1, title: "Tes artistes", subtitle: "Touche ceux que tu écoutes. On t'en suggère d'autres au fur et à mesure.")
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.6))
                TextField("", text: $query, prompt: Text("Ajouter un artiste").foregroundColor(.white.opacity(0.45)))
                    .foregroundStyle(.white)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.words)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .onChange(of: query) { _, q in search(q) }
                if searching { ProgressView().tint(.white).scaleEffect(0.8) }
                if !query.isEmpty {
                    Button { query = ""; results = [] } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.6)) }
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .glass(RoundedRectangle(cornerRadius: 14, style: .continuous), interactive: true)
            .padding(.horizontal, 24)
            .padding(.top, 14)

            ScrollView {
                let list = query.isEmpty ? pool : results
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3), spacing: 20) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, a in
                        ArtistBubble(artist: a, on: selected.contains { $0.id == a.id }, index: i) { toggle(a) }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 22)
                if loadingPool && pool.count < 6 && query.isEmpty {
                    ProgressView().tint(.white).padding(.top, 20)
                }
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.immediately)

            bottomBar(title: selected.isEmpty ? "Passer" : "Terminer", count: selected.count, enabled: true) { finish() }
        }
        .onAppear { loadPool() }
    }

    private func stepHeader(index: Int, title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if !editing || index > 0 {
                    Button {
                        withAnimation(Theme.hero) {
                            if step == .artists { step = .genres } else if !editing { step = .welcome }
                        }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .glass(Circle(), interactive: true)
                    }
                    .buttonStyle(PressStyle(scale: 0.9))
                    .opacity(editing && index == 0 ? 0 : 1)
                }
                Spacer()
                ForEach(0..<2, id: \.self) { i in
                    Capsule()
                        .fill(i <= index ? Color.white : Color.white.opacity(0.25))
                        .frame(width: i == index ? 26 : 8, height: 8)
                }
                Spacer()
                if editing {
                    Button("Annuler") { dismiss() }
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                } else {
                    Color.clear.frame(width: 34, height: 34)
                }
            }
            .animation(Theme.spring, value: index)
            Text(title)
                .font(.system(size: 36, weight: .heavy))
                .foregroundStyle(.white)
                .padding(.top, 14)
            Text(subtitle)
                .font(.system(size: 16))
                .foregroundStyle(.white.opacity(0.68))
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
    }

    private func bottomBar(title: String, count: Int, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
        } label: {
            HStack(spacing: 10) {
                Text(title)
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 14, weight: .bold).monospacedDigit())
                        .contentTransition(.numericText())
                        .foregroundStyle(.white)
                        .frame(minWidth: 26, minHeight: 26)
                        .background(.black, in: Capsule())
                }
            }
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.black)
            .frame(maxWidth: .infinity)
            .frame(height: 56)
            .background(.white.opacity(enabled ? 1 : 0.4), in: Capsule())
            .animation(Theme.bouncy, value: count)
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .padding(.horizontal, 24)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(alignment: .bottom) {
            LinearGradient(colors: [.black.opacity(0), .black.opacity(0.35)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }

    // MARK: Logique

    private func toggle(_ a: Item) {
        withAnimation(Theme.bouncy) {
            if let k = selected.firstIndex(where: { $0.id == a.id }) {
                selected.remove(at: k)
            } else {
                selected.append(a)
                if !pool.contains(where: { $0.id == a.id }) { pool.insert(a, at: 0) }
            }
        }
        if selected.contains(where: { $0.id == a.id }) { suggestSimilar(to: a) }
    }

    /// Artistes de départ des styles choisis, résolus dans le catalogue (photo + id).
    private func loadPool() {
        guard poolGenres != genres else { return }
        poolGenres = genres
        let lists = genres.compactMap { id in Genre.all.first { $0.id == id }?.seeds }
        var names: [String] = []
        let maxLen = lists.map(\.count).max() ?? 0
        for i in 0..<maxLen { for l in lists where i < l.count { names.append(l[i]) } }
        var seen = Set<String>()
        names = names.filter { seen.insert($0.lowercased()).inserted }
        names = Array(names.prefix(30))
        let already = Set(pool.map(\.id))
        if pool.isEmpty { pool = selected }
        loadingPool = true
        Task {
            await withTaskGroup(of: (Int, Item?).self) { g in
                var next = 0
                func add() {
                    guard next < names.count else { return }
                    let i = next, n = names[i]
                    next += 1
                    g.addTask { (i, await ArtistResolver.shared.resolve(n)) }
                }
                for _ in 0..<6 { add() }
                for await (_, item) in g {
                    if let item, !already.contains(item.id) {
                        await MainActor.run {
                            if !pool.contains(where: { $0.id == item.id }) {
                                withAnimation(Theme.spring) { pool.append(item) }
                            }
                        }
                    }
                    add()
                }
            }
            loadingPool = false
        }
    }

    private func suggestSimilar(to a: Item) {
        guard !expanded.contains(a.id) else { return }
        expanded.insert(a.id)
        Task {
            guard let page = try? await API.shared.artist(a.id, background: true) else { return }
            let fresh = page.similar.filter { s in !pool.contains { $0.id == s.id } }.prefix(3)
            guard !fresh.isEmpty else { return }
            withAnimation(Theme.spring) {
                let at = (pool.firstIndex { $0.id == a.id } ?? -1) + 1
                pool.insert(contentsOf: fresh, at: min(at, pool.count))
            }
        }
    }

    private func search(_ q: String) {
        searchTask?.cancel()
        let t = q.trimmingCharacters(in: .whitespaces)
        guard t.count > 1 else { results = []; searching = false; return }
        searching = true
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if Task.isCancelled { return }
            let r = (try? await API.shared.searchArtists(t)) ?? []
            if Task.isCancelled { return }
            withAnimation(Theme.spring) { results = Array(r.prefix(12)) }
            searching = false
        }
    }

    private func finish() {
        Taste.shared.save(genres: genres, artists: selected)
        HomeStore.shared.refresh()
        if editing { dismiss() }
    }
}

// MARK: - Bulles

private struct GenreBubble: View {
    let genre: Genre
    let on: Bool
    let index: Int
    let action: () -> Void
    @State private var appeared = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if on {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .heavy))
                        .transition(.scale.combined(with: .opacity))
                }
                Text(genre.name)
                    .font(.system(size: 18, weight: .semibold))
            }
            .foregroundStyle(on ? Color.black : .white)
            .padding(.horizontal, 20)
            .frame(height: 50)
            .background {
                if on {
                    Capsule().fill(LinearGradient(colors: [.white, genre.color.opacity(0.9)], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .shadow(color: genre.color.opacity(0.6), radius: 14, y: 4)
                }
            }
            .glass(Capsule(), tint: on ? nil : genre.color.opacity(0.18), interactive: true)
            .scaleEffect(on ? 1.06 : 1)
        }
        .buttonStyle(PressStyle(scale: 0.9))
        .scaleEffect(appeared ? 1 : 0.4)
        .opacity(appeared ? 1 : 0)
        .onAppear {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.6).delay(Double(index) * 0.035)) { appeared = true }
        }
    }
}

private struct ArtistBubble: View {
    let artist: Item
    let on: Bool
    let index: Int
    let action: () -> Void
    @State private var appeared = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ArtistAvatar(url: artist.thumb, size: 92)
                    .overlay {
                        Circle()
                            .stroke(Theme.brandGradient, lineWidth: on ? 3.5 : 0)
                            .padding(-5)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if on {
                            Image(systemName: "checkmark")
                                .font(.system(size: 12, weight: .heavy))
                                .foregroundStyle(.black)
                                .frame(width: 26, height: 26)
                                .background(.white, in: Circle())
                                .offset(x: 2, y: 2)
                                .transition(.scale(scale: 0.2).combined(with: .opacity))
                        }
                    }
                    .scaleEffect(on ? 0.94 : 1)
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 6)
                Text(artist.title)
                    .font(.system(size: 13.5, weight: on ? .bold : .medium))
                    .foregroundStyle(.white.opacity(on ? 1 : 0.85))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PressStyle(scale: 0.92))
        .scaleEffect(appeared ? 1 : 0.5)
        .opacity(appeared ? 1 : 0)
        .onAppear {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.65).delay(Double(min(index, 12)) * 0.03)) { appeared = true }
        }
    }
}

/// Bulles de styles qui flottent doucement (écran d'accueil).
private struct FloatingBubbles: View {
    private let items: [(String, Double, CGFloat, CGFloat)] = [
        ("Rap FR", 0.58, 0.18, 0.12), ("R&B", 0.88, 0.72, 0.08), ("Drill", 0.68, 0.48, 0.3),
        ("Afro", 0.13, 0.15, 0.48), ("Pop", 0.93, 0.8, 0.42), ("Rap US", 0.02, 0.42, 0.62),
        ("Électro", 0.5, 0.78, 0.74), ("Hip-hop", 0.09, 0.2, 0.86), ("Trap", 0.76, 0.58, 0.95),
    ]
    @State private var shown = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            GeometryReader { g in
                ForEach(Array(items.enumerated()), id: \.offset) { i, it in
                    let dx = sin(t * 0.5 + Double(i) * 1.7) * 10
                    let dy = cos(t * 0.42 + Double(i) * 2.3) * 12
                    Text(it.0)
                        .font(.system(size: 16 + CGFloat(i % 3) * 3, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glass(Capsule(), tint: Color(hue: it.1, saturation: 0.7, brightness: 0.8).opacity(0.35))
                        .position(x: it.2 * g.size.width, y: it.3 * g.size.height)
                        .offset(x: dx, y: dy)
                        .scaleEffect(shown ? 1 : 0.3)
                        .opacity(shown ? 1 : 0)
                        .animation(.spring(response: 0.7, dampingFraction: 0.6).delay(Double(i) * 0.06), value: shown)
                }
            }
        }
        .onAppear { shown = true }
    }
}

/// Mise en page « nuage » : les éléments s'enchaînent et passent à la ligne.
struct FlowLayout: Layout {
    var spacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > maxW { y += rowH + spacing; x = 0; rowH = 0 }
            x += s.width + spacing
            rowH = max(rowH, s.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { y += rowH + spacing; x = bounds.minX; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
    }
}
