import Foundation

enum ItemKind: String, Codable, Hashable {
    case song, video, album, artist, playlist
}

struct ArtistRef: Hashable, Codable {
    var name: String
    var id: String?
}

struct Song: Identifiable, Hashable, Codable {
    var id: String          // videoId
    var title: String
    var artists: [ArtistRef]
    var album: String?
    var albumId: String?
    var duration: Int       // secondes
    var thumb: URL?
    var explicit: Bool? = nil   // badge 🅴 (contenu explicite)

    var artistLine: String {
        artists.isEmpty ? "" : artists.map(\.name).joined(separator: ", ")
    }
}

struct Item: Identifiable, Hashable, Codable {
    var id: String
    var kind: ItemKind
    var title: String
    var subtitle: String
    var thumb: URL?
    var song: Song?
}

struct Shelf: Identifiable, Hashable, Codable {
    var id: String
    var title: String
    var items: [Item]

    init(id: String? = nil, title: String, items: [Item]) {
        self.id = id ?? (title + "|" + (items.first?.id ?? ""))
        self.title = title
        self.items = items
    }

    var isSongs: Bool { !items.isEmpty && items.allSatisfy { $0.song != nil } }
    var songs: [Song] { items.compactMap(\.song) }
}

struct SearchResults: Equatable {
    var top: Item?
    var songs: [Song] = []
    var videos: [Song] = []
    var albums: [Item] = []
    var artists: [Item] = []
    var playlists: [Item] = []
    /// Tous les résultats dans l'ordre de pertinence (liste « Meilleurs résultats »).
    var ordered: [Item] = []

    var isEmpty: Bool { top == nil && songs.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty }
}

struct ArtistPage: Codable {
    var id: String
    var name: String
    var thumb: URL?
    var subscribers: String
    var description: String
    var songs: [Song]
    var songsBrowseId: String?
    var shelves: [Shelf]
    var radioId: String? = nil     // RDEM… : radio de l'artiste
    var shuffleId: String? = nil   // RDAO… : lecture aléatoire de l'artiste

    /// Sorties (albums, singles) : première étagère dont les éléments sont des albums.
    var releases: [Item] {
        shelves.filter { $0.items.first?.kind == .album }.flatMap(\.items)
    }
    /// « Vous aimerez peut-être aussi »
    var similar: [Item] {
        shelves.last { $0.items.first?.kind == .artist }?.items ?? []
    }
}

struct CollectionPage: Codable {
    var id: String
    var title: String
    var subtitle: String
    var artists: [ArtistRef]
    var thumb: URL?
    var songs: [Song]
    var isAlbum: Bool
}

enum Route: Hashable {
    case artist(String)
    case album(String)
    case playlist(String)
    case userPlaylist(UUID)
    case liked
    case history
    case library(LibrarySection)
    case genre(String)
}

/// Rubriques de Ma musique (comme la Bibliothèque d'Apple Music).
enum LibrarySection: String, Hashable, CaseIterable {
    case playlists, artists, albums, songs, downloads, recent

    var title: String {
        switch self {
        case .playlists: return "Playlists"
        case .artists: return "Artistes"
        case .albums: return "Albums"
        case .songs: return "Titres"
        case .downloads: return "Téléchargés"
        case .recent: return "Écoutés récemment"
        }
    }

    var icon: String {
        switch self {
        case .playlists: return "music.note.list"
        case .artists: return "music.microphone"
        case .albums: return "square.stack"
        case .songs: return "music.note"
        case .downloads: return "arrow.down.circle"
        case .recent: return "clock.arrow.circlepath"
        }
    }
}

extension Item {
    var route: Route? {
        switch kind {
        case .artist: return .artist(id)
        case .album: return .album(id)
        case .playlist: return .playlist(id)
        default: return nil
        }
    }

    /// Année trouvée dans le sous-titre (« Single • 2026 »), pour trier les nouveautés.
    var year: Int {
        let m = subtitle.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.filter { (1950...2100).contains($0) }
        return m.last ?? 0
    }
}

/// « 1 titre », « 12 titres »
func titres(_ n: Int) -> String { n > 1 ? "\(n) titres" : "\(n) titre" }

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let s = Int(seconds)
    if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
    return String(format: "%d:%02d", s / 60, s % 60)
}
