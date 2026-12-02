import SwiftUI

/// Playlist créée par l'utilisateur.
struct UserPlaylist: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var songs: [Song]
    var created = Date()
    var sourceId: String? = nil   // playlist YouTube d'origine (import), pour la mettre à jour
}

/// « Ma musique » : titres aimés, playlists perso, historique. Stocké dans Documents (durable).
@MainActor
final class Library: ObservableObject {
    static let shared = Library()

    @Published private(set) var liked: [Song] = []
    @Published private(set) var playlists: [UserPlaylist] = []
    @Published private(set) var history: [Song] = []
    /// Éléments épinglés en haut de Ma musique (« liked », « history », « pl:<uuid> »).
    @Published private(set) var pinned: [String] = ["liked", "history"]
    /// Titres en attente d'une nouvelle playlist (affiche la boîte « Nouvelle playlist »).
    @Published var newPlaylistFor: [Song]?
    /// Petit message de confirmation en haut de l'écran.
    @Published var toast: String?

    private var likedIDs = Set<String>()
    private var toastTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?

    private struct Store: Codable {
        var liked: [Song]
        var playlists: [UserPlaylist]
        var history: [Song]
        var pinned: [String]?
    }

    nonisolated private static let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("ma-musique.json")

    private init() {
        if let d = try? Data(contentsOf: Self.file), let s = try? JSONDecoder().decode(Store.self, from: d) {
            liked = s.liked
            playlists = s.playlists
            history = s.history
            if let p = s.pinned { pinned = p }
            likedIDs = Set(liked.map(\.id))
        }
    }

    // MARK: Titres aimés

    func isLiked(_ s: Song) -> Bool { likedIDs.contains(s.id) }

    func toggleLike(_ s: Song) {
        if likedIDs.contains(s.id) {
            liked.removeAll { $0.id == s.id }
            likedIDs.remove(s.id)
        } else {
            liked.insert(s, at: 0)
            likedIDs.insert(s.id)
            show("Ajouté aux favoris")
        }
        save()
    }

    func removeLiked(at offsets: IndexSet) {
        for i in offsets.sorted(by: >) where liked.indices.contains(i) { likedIDs.remove(liked[i].id); liked.remove(at: i) }
        save()
    }

    func moveLiked(from: IndexSet, to: Int) {
        liked.move(fromOffsets: from, toOffset: to)
        save()
    }

    // MARK: Playlists

    func playlist(_ id: UUID) -> UserPlaylist? { playlists.first { $0.id == id } }

    @discardableResult
    func create(name: String, songs: [Song] = [], sourceId: String? = nil) -> UUID {
        let n = name.trimmingCharacters(in: .whitespaces)
        var seen = Set<String>()
        let p = UserPlaylist(name: n.isEmpty ? "Ma playlist" : n, songs: songs.filter { seen.insert($0.id).inserted }, sourceId: sourceId)
        withAnimation(Theme.spring) { playlists.insert(p, at: 0) }
        show(songs.isEmpty ? "Playlist « \(p.name) » créée" : "« \(p.name) » ajoutée à Ma musique")
        save()
        return p.id
    }

    func add(_ songs: [Song], to id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        let known = Set(playlists[i].songs.map(\.id))
        let fresh = songs.filter { !known.contains($0.id) }
        playlists[i].songs.append(contentsOf: fresh)
        show(fresh.isEmpty ? "Déjà dans « \(playlists[i].name) »" : "Ajouté à « \(playlists[i].name) »")
        save()
    }

    func remove(at offsets: IndexSet, from id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].songs.remove(atOffsets: offsets)
        save()
    }

    func move(from: IndexSet, to: Int, in id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].songs.move(fromOffsets: from, toOffset: to)
        save()
    }

    /// Playlist déjà importée depuis cette source YouTube.
    func imported(_ sourceId: String) -> UserPlaylist? { playlists.first { $0.sourceId == sourceId } }

    func replaceSongs(_ id: UUID, with songs: [Song]) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        var seen = Set<String>()
        playlists[i].songs = songs.filter { seen.insert($0.id).inserted }
        show("« \(playlists[i].name) » mise à jour")
        save()
    }

    func rename(_ id: UUID, to name: String) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        let n = name.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty { playlists[i].name = n; save() }
    }

    func delete(_ id: UUID) {
        withAnimation(Theme.spring) {
            playlists.removeAll { $0.id == id }
            pinned.removeAll { $0 == "pl:" + id.uuidString }
        }
        save()
    }

    // MARK: Épinglés (comme Apple Music : 6 au maximum)

    func isPinned(_ key: String) -> Bool { pinned.contains(key) }

    func togglePin(_ key: String) {
        withAnimation(Theme.spring) {
            if let i = pinned.firstIndex(of: key) {
                pinned.remove(at: i)
            } else {
                pinned.insert(key, at: 0)
                if pinned.count > 6 { pinned.removeLast(pinned.count - 6) }
            }
        }
        save()
    }

    // MARK: Vues de la bibliothèque (calculées à partir des titres enregistrés)

    /// Tous les titres de Ma musique (aimés, puis playlists), sans doublon.
    var allSongs: [Song] {
        var seen = Set<String>()
        return (liked + playlists.flatMap(\.songs)).filter { seen.insert($0.id).inserted }
    }

    struct LibAlbum: Identifiable, Hashable {
        var id: String
        var title: String
        var artist: String
        var thumb: URL?
        var songs: [Song]
    }

    /// Albums des titres enregistrés (dans l'ordre d'ajout).
    var albums: [LibAlbum] {
        var order: [String] = []
        var map: [String: LibAlbum] = [:]
        for s in allSongs {
            guard let id = s.albumId, let t = s.album else { continue }
            if map[id] == nil {
                order.append(id)
                map[id] = LibAlbum(id: id, title: t, artist: s.artists.first?.name ?? "", thumb: s.thumb, songs: [])
            }
            map[id]?.songs.append(s)
        }
        return order.compactMap { map[$0] }
    }

    struct LibArtist: Identifiable, Hashable {
        var id: String { name.lowercased() }
        var name: String
        var browseId: String?
        var count: Int
    }

    /// Artistes des titres enregistrés, par ordre alphabétique.
    var artists: [LibArtist] {
        var map: [String: LibArtist] = [:]
        for s in allSongs {
            for a in s.artists {
                let k = a.name.lowercased()
                guard !k.isEmpty else { continue }
                if var e = map[k] {
                    e.count += 1
                    if e.browseId == nil { e.browseId = a.id }
                    map[k] = e
                } else {
                    map[k] = LibArtist(name: a.name, browseId: a.id, count: 1)
                }
            }
        }
        return map.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Historique

    /// Tests automatiques : les écoutes ne vont pas dans l'historique de l'utilisateur.
    var recordsPlays = true

    func recordPlay(_ s: Song) {
        guard recordsPlays else { return }
        history.removeAll { $0.id == s.id }
        history.insert(s, at: 0)
        if history.count > 60 { history.removeLast(history.count - 60) }
        save()
    }

    func removeHistory(at offsets: IndexSet) {
        history.remove(atOffsets: offsets)
        save()
    }

    func clearHistory() {
        history = []
        save()
    }

    // MARK: Divers

    func show(_ message: String) {
        toastTask?.cancel()
        withAnimation(Theme.bouncy) { toast = message }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if Task.isCancelled { return }
            withAnimation(Theme.spring) { toast = nil }
        }
    }

    private func save() {
        saveTask?.cancel()
        let store = Store(liked: liked, playlists: playlists, history: history, pinned: pinned)
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if Task.isCancelled { return }
            if let d = try? JSONEncoder().encode(store) { try? d.write(to: Self.file, options: .atomic) }
        }
    }
}
