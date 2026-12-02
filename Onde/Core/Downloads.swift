import Foundation
import SwiftUI

/// Avancement des téléchargements (séparé : seules les vues qui l'affichent se redessinent).
@MainActor
final class DownloadProgress: ObservableObject {
    static let shared = DownloadProgress()
    @Published var value: [String: Double] = [:]
}

/// Titres téléchargés pour l'écoute sans réseau (Documents/Hors ligne, fichiers .m4a).
/// Le fichier est récupéré par plages bornées (rapide), avec le même correctif d'en-tête
/// que la lecture en ligne (durée correcte).
@MainActor
final class Downloads: ObservableObject {
    static let shared = Downloads()

    @Published private(set) var songs: [Song] = []
    @Published private(set) var ids = Set<String>()
    private var queue: [Song] = []
    private var running = 0

    nonisolated static let dir: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Hors ligne", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        var dd = d
        try? dd.setResourceValues(v)
        return d
    }()
    nonisolated private static let index = dir.appendingPathComponent("index.json")

    /// Fichier local d'un titre, s'il est téléchargé (lecture sûre depuis n'importe quel fil).
    nonisolated static func localFile(_ id: String) -> URL? {
        let u = dir.appendingPathComponent(id + ".m4a")
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    private init() {
        if let d = try? Data(contentsOf: Self.index), let list = try? JSONDecoder().decode([Song].self, from: d) {
            songs = list.filter { Self.localFile($0.id) != nil }
            ids = Set(songs.map(\.id))
        }
    }

    func isDownloaded(_ s: Song) -> Bool { ids.contains(s.id) }
    func isDownloading(_ s: Song) -> Bool { queue.contains(s) || DownloadProgress.shared.value[s.id] != nil }

    func download(_ list: [Song]) {
        let fresh = list.filter { !ids.contains($0.id) && !isDownloading($0) }
        guard !fresh.isEmpty else { Library.shared.show("Déjà téléchargé"); return }
        queue.append(contentsOf: fresh)
        for s in fresh { DownloadProgress.shared.value[s.id] = 0 }
        Library.shared.show(fresh.count == 1 ? "Téléchargement de « \(fresh[0].title) »" : "Téléchargement de \(titres(fresh.count))")
        pump()
    }

    func remove(_ id: String) {
        if let u = Self.localFile(id) { try? FileManager.default.removeItem(at: u) }
        songs.removeAll { $0.id == id }
        ids.remove(id)
        save()
    }

    func removeAll() {
        for s in songs { if let u = Self.localFile(s.id) { try? FileManager.default.removeItem(at: u) } }
        songs = []
        ids = []
        save()
    }

    /// Place occupée sur l'iPhone.
    var bytes: Int64 {
        songs.reduce(0) { sum, s in
            let n = (Self.localFile(s.id).flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? Int64 }) ?? 0
            return sum + n
        }
    }

    private func pump() {
        while running < 2, !queue.isEmpty {
            let s = queue.removeFirst()
            running += 1
            Task {
                let ok = await Self.fetch(s) { p in DownloadProgress.shared.value[s.id] = p }
                running -= 1
                DownloadProgress.shared.value[s.id] = nil
                if ok {
                    songs.insert(s, at: 0)
                    ids.insert(s.id)
                    save()
                } else {
                    Metrics.log("téléchargement impossible : \(s.title)")
                }
                if queue.isEmpty && running == 0 { Library.shared.show("Téléchargements terminés") }
                pump()
            }
        }
    }

    private func save() {
        let list = songs
        Task.detached(priority: .utility) {
            if let d = try? JSONEncoder().encode(list) { try? d.write(to: Self.index, options: .atomic) }
        }
    }

    /// Télécharge le fichier audio complet (plages de 1 Mo, 3 à la fois), corrige l'en-tête et l'enregistre.
    nonisolated private static func fetch(_ s: Song, progress: @escaping @MainActor (Double) -> Void) async -> Bool {
        guard let st = try? await API.shared.stream(s.id), let url = st.url,
              let len = StreamResource.contentLength(of: url), len > 0 else { return false }
        let chunk: Int64 = 1024 * 1024
        let ranges = stride(from: Int64(0), to: len, by: Int(chunk)).map { ($0, min(len - 1, $0 + chunk - 1)) }
        var parts = [Data?](repeating: nil, count: ranges.count)
        var done = 0
        var next = 0
        await withTaskGroup(of: (Int, Data?).self) { g in
            func add() {
                guard next < ranges.count else { return }
                let i = next, r = ranges[i]
                next += 1
                g.addTask {
                    for _ in 0..<3 {
                        if let d = try? await StreamResource.fetch(url, from: r.0, to: r.1) { return (i, d) }
                    }
                    return (i, nil)
                }
            }
            for _ in 0..<3 { add() }
            while let (i, d) = await g.next() {
                parts[i] = d
                done += 1
                let p = Double(done) / Double(ranges.count)
                await progress(p)
                add()
            }
        }
        guard parts.allSatisfy({ $0 != nil }) else { return false }
        var data = Data(capacity: Int(len))
        for p in parts { data.append(p!) }
        guard Int64(data.count) == len else { return false }
        MP4Fix.patchHead(&data)
        let dest = dir.appendingPathComponent(s.id + ".m4a")
        do { try data.write(to: dest, options: .atomic) } catch { return false }
        Metrics.log("téléchargé : \(s.title) (\(data.count / 1024) Ko)")
        return true
    }
}
