import Foundation

/// Cache disque JSON (dossier Caches) : l'app s'ouvre sur le contenu précédent puis se rafraîchit en silence.
enum DiskCache {
    private static let dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("onde-pages", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private static let io = DispatchQueue(label: "onde.diskcache", qos: .utility)

    private static func file(_ key: String) -> URL {
        let safe = String(key.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" })
        return dir.appendingPathComponent(safe + ".json")
    }

    static func load<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        guard let data = try? Data(contentsOf: file(key)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func age(_ key: String) -> TimeInterval? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: file(key).path),
              let d = a[.modificationDate] as? Date else { return nil }
        return Date().timeIntervalSince(d)
    }

    static func save<T: Encodable>(_ value: T, _ key: String) {
        let url = file(key)
        nonisolated(unsafe) let v = value
        io.async {
            // Encodage JSON en arrière-plan : jamais sur le fil principal.
            guard let data = try? JSONEncoder().encode(v) else { return }
            if !FileManager.default.fileExists(atPath: dir.path) {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            try? data.write(to: url, options: .atomic)
        }
    }

    static func remove(_ key: String) {
        try? FileManager.default.removeItem(at: file(key))
    }
}

/// Mesures de latence (appui → premier son, lancement), visibles dans la console Xcode.
enum Metrics {
    /// Durée écoulée depuis le démarrage du processus (lancement à froid réel).
    static func sinceProcessStart() -> Int {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return -1 }
        let st = info.kp_proc.p_starttime
        let start = Double(st.tv_sec) + Double(st.tv_usec) / 1_000_000
        return Int((Date().timeIntervalSince1970 - start) * 1000)
    }

    /// Détail de diagnostic : console Xcode en Debug seulement.
    static func trace(_ msg: String) {
        #if DEBUG
        log(msg)
        #endif
    }

    static func log(_ msg: String) {
        let line = "⏱ [Onde] \(msg)"
        print(line)
        DebugLog.append(line)
    }
}

/// Journal de mesures lisible depuis le Mac (conteneur de l'app › Documents/onde-debug.log).
enum DebugLog {
    private static let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("onde-debug.log")
    private static let q = DispatchQueue(label: "onde.debuglog", qos: .utility)
    nonisolated(unsafe) private static var checked = false
    static func append(_ s: String) {
        let stamp = String(format: "%.3f", Date().timeIntervalSince1970)
        q.async {
            // Journal plafonné (repart à zéro au-delà de 1 Mo).
            if !checked {
                checked = true
                if let n = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, n > 1_000_000 {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            let line = Data((stamp + " " + s + "\n").utf8)
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(line); try? h.close()
            } else {
                try? line.write(to: url)
            }
        }
    }
}

