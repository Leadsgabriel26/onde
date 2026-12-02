import SwiftUI

/// Un style musical proposé à l'accueil, avec quelques artistes de départ (résolus via la recherche).
struct Genre: Identifiable, Hashable {
    let id: String
    let name: String
    let hue: Double
    let seeds: [String]

    var color: Color { Color(hue: hue, saturation: 0.72, brightness: 0.95) }
    var deep: Color { Color(hue: hue, saturation: 0.85, brightness: 0.55) }

    static let all: [Genre] = [
        Genre(id: "rapfr", name: "Rap FR", hue: 0.58, seeds: ["Ninho", "Gazo", "Jul", "Werenoi", "SDM", "PNL", "Damso", "Tiakola", "Booba", "Niska", "Hamza", "Nekfeu"]),
        Genre(id: "rapus", name: "Rap US", hue: 0.02, seeds: ["Travis Scott", "Drake", "Kendrick Lamar", "Future", "21 Savage", "J. Cole", "Lil Baby", "Playboi Carti"]),
        Genre(id: "hiphop", name: "Hip-hop", hue: 0.09, seeds: ["Eminem", "Kanye West", "Tyler, The Creator", "A$AP Rocky", "Mac Miller", "Nas", "JAY-Z", "Kid Cudi"]),
        Genre(id: "drill", name: "Drill", hue: 0.68, seeds: ["Central Cee", "Pop Smoke", "Ziak", "Headie One", "Kerchak", "Digga D", "Fivio Foreign"]),
        Genre(id: "rnb", name: "R&B", hue: 0.88, seeds: ["SZA", "The Weeknd", "Frank Ocean", "Brent Faiyaz", "Daniel Caesar", "Tayc", "Summer Walker", "Chris Brown"]),
        Genre(id: "afro", name: "Afro", hue: 0.13, seeds: ["Burna Boy", "Wizkid", "Rema", "Ayra Starr", "Tems", "Asake", "Dadju", "Aya Nakamura"]),
        Genre(id: "pop", name: "Pop", hue: 0.93, seeds: ["Dua Lipa", "Taylor Swift", "Billie Eilish", "Sabrina Carpenter", "Ariana Grande", "Angèle", "Harry Styles"]),
        Genre(id: "electro", name: "Électro", hue: 0.5, seeds: ["Daft Punk", "Fred again..", "David Guetta", "Justice", "Calvin Harris", "Kavinsky", "Kungs"]),
        Genre(id: "trap", name: "Trap", hue: 0.76, seeds: ["Future", "Young Thug", "Gunna", "Lil Uzi Vert", "Metro Boomin", "Don Toliver"]),
        Genre(id: "latino", name: "Latino", hue: 0.04, seeds: ["Bad Bunny", "Karol G", "Rosalía", "J Balvin", "Feid", "Peso Pluma"]),
        Genre(id: "varfr", name: "Chanson FR", hue: 0.62, seeds: ["Stromae", "Angèle", "Vianney", "Zaz", "Clara Luciani", "Indochine"]),
        Genre(id: "soul", name: "Soul & Funk", hue: 0.07, seeds: ["Anderson .Paak", "Amy Winehouse", "Stevie Wonder", "Marvin Gaye", "Silk Sonic"]),
        Genre(id: "rock", name: "Rock", hue: 0.0, seeds: ["Arctic Monkeys", "Nirvana", "Red Hot Chili Peppers", "Imagine Dragons", "Tame Impala"]),
        Genre(id: "amapiano", name: "Amapiano", hue: 0.33, seeds: ["Tyla", "Kabza De Small", "Uncle Waffles", "DJ Maphorisa"]),
        Genre(id: "kpop", name: "K-pop", hue: 0.83, seeds: ["BTS", "BLACKPINK", "Stray Kids", "NewJeans", "TWICE"]),
        Genre(id: "jazz", name: "Jazz", hue: 0.11, seeds: ["Miles Davis", "Norah Jones", "John Coltrane", "Chet Baker"]),
    ]
}

struct TasteProfile: Codable, Equatable {
    var genres: [String] = []
    var artists: [Item] = []
    var completed = false
}

/// Goûts de l'utilisateur, sauvegardés et modifiables depuis l'accueil.
@MainActor
final class Taste: ObservableObject {
    static let shared = Taste()
    @Published private(set) var profile: TasteProfile

    private init() {
        if let d = UserDefaults.standard.data(forKey: "taste.profile"),
           let p = try? JSONDecoder().decode(TasteProfile.self, from: d) {
            profile = p
        } else {
            profile = TasteProfile()
        }
    }

    func save(genres: [String], artists: [Item]) {
        profile = TasteProfile(genres: genres, artists: artists, completed: true)
        if let d = try? JSONEncoder().encode(profile) { UserDefaults.standard.set(d, forKey: "taste.profile") }
    }

    func skip() {
        profile.completed = true
        if let d = try? JSONEncoder().encode(profile) { UserDefaults.standard.set(d, forKey: "taste.profile") }
    }

    func reset() {
        profile = TasteProfile()
        UserDefaults.standard.removeObject(forKey: "taste.profile")
    }
}

/// Résolution « nom d'artiste → fiche du catalogue » (id + photo), mise en cache sur disque.
actor ArtistResolver {
    static let shared = ArtistResolver()
    private var cache: [String: Item] = DiskCache.load([String: Item].self, "artist-resolve") ?? [:]
    private var inflight: [String: Task<[Item], Never>] = [:]
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Déjà connu (aucune requête).
    func cached(_ name: String) -> Item? { cache[name.lowercased()] }

    /// Au plus 3 recherches d'artistes à la fois, sur les connexions de fond.
    private func acquire() async {
        if active < 3 { active += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { active -= 1 } else { waiters.removeFirst().resume() }
    }

    func resolve(_ name: String) async -> Item? {
        let k = name.lowercased()
        if let c = cache[k] { return c }
        let task: Task<[Item], Never>
        if let t = inflight[k] {
            task = t
        } else {
            task = Task {
                await self.acquire()
                let r = (try? await API.shared.searchArtists(name, background: true)) ?? []
                self.release()
                return r
            }
            inflight[k] = task
        }
        let list = await task.value
        inflight[k] = nil
        if let c = cache[k] { return c }
        guard !list.isEmpty else { return nil }
        let norm: (String) -> String = { $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber } }
        let best = list.first { norm($0.title) == norm(name) } ?? list[0]
        cache[k] = best
        DiskCache.save(cache, "artist-resolve")
        return best
    }
}
