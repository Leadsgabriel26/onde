import Foundation
import AVFoundation
import os

/// Chargeur audio maison pour les URL googlevideo.
///
/// Pourquoi : laissé à lui-même, AVPlayer ouvre une requête « tout le fichier » que le serveur
/// sert au rythme de la lecture (≈ 2 min par titre) ; tant qu'elle reste ouverte, le titre suivant
/// attend (jusqu'à 20 s mesurées). Ici, AVPlayer demande ses octets à Onde, qui les récupère par
/// plages bornées (≈ 0,1 s par Mo) avec ses propres connexions, et coupe tout au changement de titre.
final class StreamResource: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let scheme = "ondestream"
    private static let queue = DispatchQueue(label: "onde.streamloader", qos: .userInitiated)
    private static var assocKey: UInt8 = 0

    /// Connexions dédiées à l'audio (séparées du catalogue et des images).
    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15
        c.httpMaximumConnectionsPerHost = 4
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    let url: URL
    let length: Int64
    private let tasks = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: (task: Task<Void, Never>, req: AVAssetResourceLoadingRequest)]())

    init(url: URL, length: Int64) {
        self.url = url
        self.length = length
    }

    deinit { cancelAll() }

    /// Taille du fichier, lue dans l'URL (paramètre clen) : aucune requête nécessaire.
    static func contentLength(of url: URL) -> Int64? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "clen" }?.value.flatMap { Int64($0) }
    }

    /// Durée réelle annoncée par le serveur (paramètre dur de l'URL).
    static func serverDuration(of url: URL) -> Double? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "dur" }?.value.flatMap { Double($0) }
    }

    /// Asset AVFoundation dont les octets passent par ce chargeur (nil si la taille est inconnue).
    static func asset(for url: URL) -> AVURLAsset? {
        guard let len = contentLength(of: url), len > 0,
              var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        c.scheme = scheme
        guard let custom = c.url else { return nil }
        let asset = AVURLAsset(url: custom)
        let res = StreamResource(url: url, length: len)
        asset.resourceLoader.setDelegate(res, queue: queue)
        // L'asset garde son chargeur en vie (le délégué est une référence faible).
        objc_setAssociatedObject(asset, &assocKey, res, .OBJC_ASSOCIATION_RETAIN)
        return asset
    }

    /// Coupe tous les téléchargements de cet asset (changement de titre).
    static func cancel(_ asset: AVAsset) {
        (objc_getAssociatedObject(asset, &assocKey) as? StreamResource)?.cancelAll()
    }

    func cancelAll() {
        let all = tasks.withLock { t -> [(task: Task<Void, Never>, req: AVAssetResourceLoadingRequest)] in
            let v = Array(t.values)
            t.removeAll()
            return v
        }
        all.forEach { $0.task.cancel() }
        // Les demandes laissées ouvertes bloquent AVPlayer plusieurs secondes : on les clôt.
        Self.queue.async {
            for (_, req) in all where !req.isFinished && !req.isCancelled { req.finishLoading(with: URLError(.cancelled)) }
        }
    }

    // MARK: AVAssetResourceLoaderDelegate

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource req: AVAssetResourceLoadingRequest) -> Bool {
        if let info = req.contentInformationRequest {
            #if DEBUG
            let ct = ProcessInfo.processInfo.environment["ONDE_CT"] ?? "public.mpeg-4"
            #else
            let ct = "public.mpeg-4"
            #endif
            info.contentType = ct
            info.contentLength = length
            info.isByteRangeAccessSupported = true
        }
        guard let dr = req.dataRequest else {
            req.finishLoading()
            return true
        }
        let start = dr.requestedOffset
        let end = dr.requestsAllDataToEndOfResource ? length - 1 : min(length - 1, start + Int64(dr.requestedLength) - 1)
        Metrics.trace("· chargeur : demande \(start)-\(end) (jusqu'à la fin : \(dr.requestsAllDataToEndOfResource), info : \(req.contentInformationRequest != nil))")
        let key = ObjectIdentifier(req)
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            await self?.serve(req, dr, from: start, to: end)
            _ = self?.tasks.withLock { $0.removeValue(forKey: key) }
        }
        tasks.withLock { $0[key] = (task, req) }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel req: AVAssetResourceLoadingRequest) {
        Metrics.trace("· chargeur : AVPlayer annule une demande")
        tasks.withLock { $0.removeValue(forKey: ObjectIdentifier(req)) }?.task.cancel()
    }

    /// Envoie la plage demandée par morceaux bornés, téléchargés jusqu'à 3 à la fois et remis dans l'ordre.
    /// (AVPlayer parcourt tout le fichier avant de démarrer : plus vite il l'a, plus vite le son part.)
    private func serve(_ req: AVAssetResourceLoadingRequest, _ dr: AVAssetResourceLoadingDataRequest, from start: Int64, to end: Int64) async {
        // Découpage : 256 Ko, 512 Ko, puis 1 Mo.
        var ranges: [(Int64, Int64)] = []
        var o = start
        var n = 0
        while o <= end {
            let size: Int64 = n == 0 ? 256 * 1024 : (n == 1 ? 512 * 1024 : 1024 * 1024)
            ranges.append((o, min(end, o + size - 1)))
            o += size
            n += 1
        }
        let url = self.url
        func load(_ r: (Int64, Int64)) -> Task<Data, Error> {
            Task.detached(priority: .userInitiated) {
                if let head = HeadCache.shared.slice(url, from: r.0, to: r.1) { return head }
                // Début du fichier : toujours tiré de l'en-tête corrigé (voir MP4Fix).
                if r.0 < HeadCache.size {
                    let head = try await HeadCache.shared.head(url)
                    let hc = Int64(head.count)
                    if r.0 >= hc { return try await Self.fetch(url, from: r.0, to: r.1) }
                    var part = head.subdata(in: Int(r.0)..<Int(min(hc, r.1 + 1)))
                    if r.1 >= hc { part.append(try await Self.fetch(url, from: hc, to: r.1)) }
                    return part
                }
                return try await Self.fetch(url, from: r.0, to: r.1)
            }
        }
        var pending: [Task<Data, Error>] = []
        var next = 0
        defer { pending.forEach { $0.cancel() } }
        while true {
            while pending.count < 3 && next < ranges.count {
                pending.append(load(ranges[next]))
                next += 1
            }
            guard !pending.isEmpty else { break }
            let task = pending.removeFirst()
            let data: Data
            do {
                data = try await task.value
            } catch {
                if Task.isCancelled || req.isCancelled { return }
                Metrics.trace("· chargeur : erreur \(error.localizedDescription)")
                Self.queue.async { if !req.isFinished && !req.isCancelled { req.finishLoading(with: error) } }
                return
            }
            if Task.isCancelled || req.isCancelled { return }
            Self.queue.sync { if !req.isFinished && !req.isCancelled { dr.respond(with: data) } }
        }
        Self.queue.async { if !req.isFinished && !req.isCancelled { req.finishLoading() } }
    }

    static func fetch(_ url: URL, from: Int64, to: Int64) async throws -> Data {
        #if DEBUG
        // Test : serveur qui bride (démarrage très lent).
        if ProcessInfo.processInfo.environment["ONDE_SLOWSTREAM"] == "1" { try await Task.sleep(nanoseconds: 8_000_000_000) }
        #endif
        var r = URLRequest(url: url)
        r.setValue("bytes=\(from)-\(to)", forHTTPHeaderField: "Range")
        r.setValue(API.visionUA, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 206 || code == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}

/// Début (256 Ko) des titres à venir, gardé en mémoire : le premier son part sans attendre le réseau.
final class HeadCache: @unchecked Sendable {
    static let shared = HeadCache()
    static let size: Int64 = 256 * 1024
    private let cache = NSCache<NSURL, NSData>()

    init() { cache.countLimit = 16 }

    /// Adresses que le serveur sert au ralenti (bridage) : le début (256 Ko) a mis plus de 3 s.
    /// Lues en HLS : sinon AVPlayer attend tout le fichier à vitesse réduite (5 à 60 s).
    private let slow = OSAllocatedUnfairLock(initialState: Set<URL>())
    func isSlow(_ url: URL) -> Bool { slow.withLock { $0.contains(url) } }

    func slice(_ url: URL, from: Int64, to: Int64) -> Data? {
        guard from >= 0, from <= to, let d = cache.object(forKey: url as NSURL) as Data?, Int64(d.count) > to else { return nil }
        return d.subdata(in: Int(from)..<Int(to + 1))
    }

    /// Début du fichier : mémoire, sinon téléchargement (requêtes simultanées regroupées).
    private let waiting = OSAllocatedUnfairLock(initialState: [URL: Task<Data, Error>]())
    func head(_ url: URL) async throws -> Data {
        if let d = cache.object(forKey: url as NSURL) { return d as Data }
        let task: Task<Data, Error> = waiting.withLock { w in
            if let t = w[url] { return t }
            let t = Task.detached(priority: .userInitiated) { () throws -> Data in
                let t0 = Date()
                var d = try await StreamResource.fetch(url, from: 0, to: Self.size - 1)
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                if ms > 3000 {
                    _ = self.slow.withLock { $0.insert(url) }
                    Metrics.log("serveur audio bridé (\(ms) ms pour 256 Ko) : lecture en HLS")
                }
                MP4Fix.patchHead(&d)
                self.cache.setObject(d as NSData, forKey: url as NSURL)
                return d
            }
            w[url] = t
            return t
        }
        defer { _ = waiting.withLock { $0.removeValue(forKey: url) } }
        return try await task.value
    }

    func prefetch(_ url: URL) {
        guard cache.object(forKey: url as NSURL) == nil, StreamResource.contentLength(of: url) != nil else { return }
        Task.detached(priority: .utility) { _ = try? await self.head(url) }
    }
}

/// Correctif des fichiers audio YouTube (fin 2026) : l'en-tête « moov » d'un MP4 fragmenté annonce
/// désormais la durée totale, que AVPlayer ajoute à celle des fragments → durée doublée
/// (le son s'arrête à mi-parcours puis le lecteur reste bloqué jusqu'au double).
/// On remet ces durées à zéro, comme dans un fichier DASH classique. Mêmes tailles : aucun décalage.
enum MP4Fix {
    static func patchHead(_ data: inout Data) {
        #if DEBUG
        let mode = ProcessInfo.processInfo.environment["ONDE_PATCH"] ?? "all"
        if mode == "none" { return }
        #else
        let mode = "all"
        #endif
        data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            guard let p = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let n = raw.count
            func u32(_ o: Int) -> UInt32 { o + 4 <= n ? (UInt32(p[o]) << 24 | UInt32(p[o+1]) << 16 | UInt32(p[o+2]) << 8 | UInt32(p[o+3])) : 0 }
            func zero(_ o: Int, _ len: Int) { if o + len <= n { for i in 0..<len { p[o + i] = 0 } } }
            let containers: Set<String> = ["moov", "trak", "mdia", "edts"]
            func walk(_ start: Int, _ end: Int) {
                var o = start
                while o + 8 <= end {
                    let size = Int(u32(o))
                    guard size >= 8, o + size <= end else { return }
                    let type = String(bytes: [p[o+4], p[o+5], p[o+6], p[o+7]], encoding: .ascii) ?? ""
                    let body = o + 8
                    let v = p[body]
                    switch type {
                    case "mvhd" where mode == "all" || mode == "mvhd":
                        // version 0 : durée à +16 (4 o) ; version 1 : à +24 (8 o)
                        if v == 0 { zero(body + 16, 4) } else { zero(body + 24, 8) }
                    case "tkhd" where mode == "all":
                        if v == 0 { zero(body + 20, 4) } else { zero(body + 28, 8) }
                    case "mdhd" where mode == "all":
                        if v == 0 { zero(body + 16, 4) } else { zero(body + 24, 8) }
                    case "elst" where mode == "all" || mode == "elst":
                        // durée de chaque segment d'édition à zéro (= jusqu'au bout des fragments)
                        let count = Int(u32(body + 4))
                        var e = body + 8
                        for _ in 0..<min(count, 8) {
                            if v == 1 { zero(e, 8); e += 20 } else { zero(e, 4); e += 12 }
                        }
                    default: break
                    }
                    if containers.contains(type) { walk(body, o + size) }
                    if type == "mdat" || type == "moof" { return }
                    o += size
                }
            }
            walk(0, n)
        }
    }
}
