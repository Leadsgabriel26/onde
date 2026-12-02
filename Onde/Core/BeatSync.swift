import AVFoundation
import Accelerate
import Foundation

/// Calage des temps pour AutoMix : tempo (BPM) et position des temps forts d'un extrait audio.
///
/// Les fichiers YouTube (MP4 fragmenté) ont un index « sidx » : morceaux d'environ 10 s.
/// On ne télécharge que les morceaux utiles (fin du titre en cours, début du suivant),
/// on les décode en mono 11 kHz, puis on mesure l'énergie des attaques (flux spectral)
/// pour trouver le tempo (autocorrélation) et la phase des temps (peigne).
enum BeatSync {
    struct Beats: Sendable, CustomStringConvertible {
        var bpm: Double
        var beats: [Double]        // instants des temps, en secondes dans le titre
        var confidence: Double     // > 2 : tempo net ; < 1.3 : douteux
        var description: String { String(format: "%.1f BPM (confiance %.1f, %d temps)", bpm, confidence, beats.count) }
    }

    struct Segment: Sendable { let start: Double; let duration: Double; let offset: Int64; let size: Int64 }

    static let sampleRate: Double = 11025
    static let hop = 256
    static let fftSize = 1024

    // MARK: - Structure du fichier

    /// Fin de l'en-tête (ftyp + moov) et liste des morceaux d'après l'index sidx.
    static func layout(_ head: Data) -> (initEnd: Int, segments: [Segment])? {
        head.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> (Int, [Segment])? in
            let p = raw.bindMemory(to: UInt8.self)
            let n = p.count
            func u16(_ o: Int) -> Int { o + 2 <= n ? Int(p[o]) << 8 | Int(p[o+1]) : 0 }
            func u32(_ o: Int) -> UInt32 { o + 4 <= n ? UInt32(p[o]) << 24 | UInt32(p[o+1]) << 16 | UInt32(p[o+2]) << 8 | UInt32(p[o+3]) : 0 }
            func u64(_ o: Int) -> UInt64 { UInt64(u32(o)) << 32 | UInt64(u32(o + 4)) }
            var o = 0
            var initEnd = 0
            var segs: [Segment] = []
            while o + 8 <= n {
                let size = Int(u32(o))
                guard size >= 8 else { return nil }
                let type = String(bytes: [p[o+4], p[o+5], p[o+6], p[o+7]], encoding: .ascii) ?? ""
                if type == "moov" { initEnd = o + size }
                if type == "sidx", o + size <= n {
                    let b = o + 8
                    let v = p[b]
                    let ts = Double(u32(b + 8))
                    guard ts > 0 else { return nil }
                    var q: Int
                    var ept: Double
                    var first: Int64
                    if v == 0 { ept = Double(u32(b + 12)); first = Int64(u32(b + 16)); q = b + 20 }
                    else { ept = Double(u64(b + 12)); first = Int64(u64(b + 20)); q = b + 28 }
                    let count = u16(q + 2)
                    q += 4
                    var off = Int64(o + size) + first
                    var t = ept / ts
                    for i in 0..<count {
                        let r = q + i * 12
                        let refSize = Int64(u32(r) & 0x7FFF_FFFF)
                        let dur = Double(u32(r + 4)) / ts
                        segs.append(Segment(start: t, duration: dur, offset: off, size: refSize))
                        off += refSize
                        t += dur
                    }
                    break
                }
                if type == "moof" || type == "mdat" { break }
                o += size
            }
            guard initEnd > 0, !segs.isEmpty else { return nil }
            return (initEnd, segs)
        }
    }

    // MARK: - Décodage

    /// Décode un fichier (complet ou en-tête + morceaux) en mono 11 kHz.
    /// Renvoie les échantillons et l'instant (dans le titre) du premier.
    static func decode(_ file: URL, from: Double? = nil, maxSeconds: Double = 30) async -> (samples: [Float], t0: Double)? {
        let asset = AVURLAsset(url: file)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        if let from {
            reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 44100),
                                           duration: CMTime(seconds: maxSeconds, preferredTimescale: 44100))
        }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        out.alwaysCopiesSampleData = false
        guard reader.canAdd(out) else { return nil }
        reader.add(out)
        guard reader.startReading() else { return nil }
        var samples: [Float] = []
        samples.reserveCapacity(Int(sampleRate * maxSeconds))
        var t0: Double?
        let limit = Int(sampleRate * maxSeconds)
        while samples.count < limit, let sb = out.copyNextSampleBuffer() {
            if t0 == nil {
                let pts = CMSampleBufferGetPresentationTimeStamp(sb).seconds
                t0 = pts.isFinite ? pts : 0
            }
            guard let bb = CMSampleBufferGetDataBuffer(sb) else { continue }
            var len = 0
            var ptr: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(bb, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr) == noErr,
                  let ptr else { continue }
            let count = len / MemoryLayout<Float>.size
            ptr.withMemoryRebound(to: Float.self, capacity: count) { f in
                samples.append(contentsOf: UnsafeBufferPointer(start: f, count: count))
            }
        }
        reader.cancelReading()
        guard let t0, samples.count > Int(sampleRate * 4) else { return nil }
        return (samples, t0)
    }

    // MARK: - Analyse

    /// Tempo et temps forts d'un extrait (≥ 4 s).
    static func analyze(_ samples: [Float], t0: Double) -> Beats? {
        let env = onsetEnvelope(samples)
        let fps = sampleRate / Double(hop)
        guard env.count > Int(fps * 4) else { return nil }

        // Tempo : autocorrélation de l'enveloppe, entre 70 et 180 BPM, légère préférence autour de 115.
        let minLag = Int((60.0 / 180.0) * fps), maxLag = Int((60.0 / 70.0) * fps) + 1
        var ac = [Double](repeating: 0, count: maxLag + 2)
        for lag in max(1, minLag - 1)...(maxLag + 1) where lag < env.count {
            var s: Float = 0
            vDSP_dotpr(env, 1, Array(env[lag...]), 1, &s, vDSP_Length(env.count - lag))
            ac[lag] = Double(s) / Double(env.count - lag)
        }
        var best = minLag
        var bestScore = -Double.infinity
        for lag in minLag...maxLag {
            let bpm = 60 * fps / Double(lag)
            let w = exp(-0.5 * pow(log2(bpm / 115) / 1.0, 2))
            // Les multiples du tempo doivent aussi « sonner » : renforce le vrai tempo.
            let twice = 2 * lag < ac.count ? ac[2 * lag] : (2 * lag < env.count ? autocorr(env, 2 * lag) : 0)
            let score = (ac[lag] + 0.5 * twice) * w
            if score > bestScore { bestScore = score; best = lag }
        }
        // Retard fractionnaire (parabole).
        var lag = Double(best)
        if best > minLag, best < maxLag {
            let a = ac[best - 1], b = ac[best], c = ac[best + 1]
            let den = a - 2 * b + c
            if abs(den) > 1e-12 { lag += max(-0.5, min(0.5, 0.5 * (a - c) / den)) }
        }
        let range = ac[minLag...maxLag]
        let mean = range.reduce(0, +) / Double(range.count)
        let sd = sqrt(range.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(range.count))
        let confidence = sd > 0 ? (ac[best] - mean) / sd : 0

        // Affinage conjoint tempo + phase : peigne (moyenne des attaques tous les « lag » à partir de φ),
        // tempo cherché à ±2 % autour de l'estimation, au centième de trame.
        func comb(_ lg: Double, _ ph: Double) -> Double {
            var s = 0.0, c = 0
            var x = ph
            while x < Double(env.count - 1) {
                let i = Int(x), f = x - Double(i)
                s += Double(env[i]) * (1 - f) + Double(env[i + 1]) * f
                c += 1
                x += lg
            }
            return c > 0 ? s / Double(c) : 0
        }
        var bestPhase = 0.0
        var bestSum = -Double.infinity
        var bestLag = lag
        var lg = lag * 0.98
        while lg <= lag * 1.02 {
            var phi = 0.0
            while phi < lg {
                let v = comb(lg, phi)
                if v > bestSum { bestSum = v; bestPhase = phi; bestLag = lg }
                phi += 0.25
            }
            lg += 0.02
        }
        lag = bestLag
        // Le flux spectral d'une trame décrit le milieu de sa fenêtre.
        let offset = Double(fftSize / 2) / sampleRate
        var beats: [Double] = []
        var x = bestPhase
        while x < Double(env.count) {
            beats.append(t0 + x * Double(hop) / sampleRate + offset)
            x += lag
        }
        return Beats(bpm: 60 * fps / lag, beats: beats, confidence: confidence)
    }

    private static func autocorr(_ env: [Float], _ lag: Int) -> Double {
        guard lag < env.count else { return 0 }
        var s: Float = 0
        vDSP_dotpr(env, 1, Array(env[lag...]), 1, &s, vDSP_Length(env.count - lag))
        return Double(s) / Double(env.count - lag)
    }

    /// Flux spectral (somme des hausses d'énergie par fréquence), lissé et centré.
    static func onsetEnvelope(_ x: [Float]) -> [Float] {
        let n = fftSize, half = n / 2
        let log2n = vDSP_Length(log2(Double(n)))
        guard x.count > n, let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        let frames = (x.count - n) / hop
        var prev = [Float](repeating: 0, count: half)
        var env = [Float](repeating: 0, count: frames)
        var frame = [Float](repeating: 0, count: n)
        var re = [Float](repeating: 0, count: half)
        var im = [Float](repeating: 0, count: half)
        var mag = [Float](repeating: 0, count: half)
        for f in 0..<frames {
            x.withUnsafeBufferPointer { xp in
                vDSP_vmul(xp.baseAddress! + f * hop, 1, window, 1, &frame, 1, vDSP_Length(n))
            }
            re.withUnsafeMutableBufferPointer { rp in
                im.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    frame.withUnsafeBufferPointer { fp in
                        fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
                            vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &mag, 1, vDSP_Length(half))
                }
            }
            // Compression logarithmique, puis hausse positive par rapport à la trame précédente.
            // Les graves (≤ 150 Hz : grosse caisse, basse) comptent triple : ce sont eux qui marquent le temps,
            // pas les charlestons (rap) qui tombent souvent entre deux temps.
            var s: Float = 0
            for k in 1..<half {
                let v = logf(1 + 1000 * mag[k])
                let d = v - prev[k]
                if d > 0 { s += k <= 14 ? 3 * d : d }
                prev[k] = v
            }
            env[f] = f == 0 ? 0 : s
        }
        // Retire la moyenne locale (~0,5 s) et garde les pics.
        let w = 11
        var out = [Float](repeating: 0, count: frames)
        var acc: Float = 0
        for i in 0..<frames {
            acc += env[i]
            if i >= 2 * w + 1 { acc -= env[i - 2 * w - 1] }
            let c = i - w
            if c >= 0 {
                let m = acc / Float(min(i + 1, 2 * w + 1))
                out[c] = max(0, env[c] - m)
            }
        }
        var maxV: Float = 0
        vDSP_maxv(out, 1, &maxV, vDSP_Length(frames))
        if maxV > 0 { var k = 1 / maxV; vDSP_vsmul(out, 1, &k, &out, 1, vDSP_Length(frames)) }
        return out
    }

    /// Analyse fiable seulement : l'extrait est coupé en deux moitiés qui doivent donner le même tempo
    /// (±1,5 %) et des temps au même endroit (±40 ms). Sinon nil → simple fondu, sans calage.
    static func analyzeReliable(_ x: [Float], t0: Double) -> Beats? {
        guard let all = analyze(x, t0: t0), all.confidence >= 1.5 else { return nil }
        let h = x.count / 2
        guard h > Int(sampleRate * 6),
              let a = analyze(Array(x[..<h]), t0: t0),
              let b = analyze(Array(x[h...]), t0: t0 + Double(h) / sampleRate) else { return nil }
        let period = 60 / all.bpm
        // Distance (s) des temps du milieu de la moitié à la grille de l'extrait entier.
        // On prend la meilleure de trois temps voisins : une moitié lue au double tempo a un temps sur deux
        // entre les temps de la grille.
        func phaseError(_ y: Beats) -> Double {
            let m = y.beats.count / 2
            return y.beats[max(0, m - 1)...min(y.beats.count - 1, m + 1)].map { t -> Double in
                var d = (t - all.beats[0]).truncatingRemainder(dividingBy: period)
                if d > period / 2 { d -= period }
                if d < -period / 2 { d += period }
                return abs(d)
            }.min() ?? 1
        }
        // Même pulsation : même tempo, ou double / moitié (charlestons du rap), et temps au même endroit.
        func agrees(_ part: Beats) -> Bool {
            let r = part.bpm / all.bpm
            return [1.0, 2.0, 0.5].contains(where: { abs(r / $0 - 1) < 0.015 }) && phaseError(part) < 0.04
        }
        let ok = [a, b].filter(agrees).count
        // Les deux moitiés d'accord ; ou une seule si l'ensemble est très net
        // (une moitié de 10 s prend parfois les triolets du rap pour le tempo : 133 ↔ 100).
        guard ok == 2 || (ok == 1 && all.confidence >= 2.0) else { return nil }
        return all
    }

    // MARK: - Mélange calé

    /// Plan d'un mélange calé : vitesse du titre suivant et repères (temps de A ↔ temps de B).
    struct Plan: Sendable, CustomStringConvertible {
        var rate: Double          // vitesse du titre suivant pendant le mélange
        var startB: Double        // position de départ du titre suivant
        var refA: Double          // un temps de A…
        var refB: Double          // …qui tombe sur ce temps de B
        var description: String { String(format: "vitesse ×%.3f, départ du suivant à %.2f s (temps A %.2f ↔ B %.2f)", rate, startB, refA, refB) }
    }

    /// A = fin du titre en cours (mélange à `mixAt`), B = début du suivant. Nil si les tempos sont trop éloignés.
    static func plan(a: Beats, b: Beats, mixAt: Double, maxStretch: Double = 0.08) -> Plan? {
        guard a.confidence > 1.2, b.confidence > 1.2 else { return nil }
        // Même tempo, ou double/moitié (rap 70 ↔ 140).
        var rate: Double?
        for m in [1.0, 2.0, 0.5] {
            let r = a.bpm * m / b.bpm
            if abs(r - 1) <= maxStretch, rate.map({ abs(r - 1) < abs($0 - 1) }) ?? true { rate = r }
        }
        guard let rate else { return nil }
        // Premier temps de A après le début du mélange, premier temps net de B.
        guard let a1 = a.beats.first(where: { $0 >= mixAt + 0.05 }) else { return nil }
        let wait = a1 - mixAt                       // secondes avant ce temps de A
        // B doit atteindre un de ses temps exactement quand A atteint a1 : départ = temps_B − vitesse × attente.
        guard let bk = b.beats.first(where: { $0 - rate * wait >= 0 }) else { return nil }
        return Plan(rate: rate, startB: bk - rate * wait, refA: a1, refB: bk)
    }
}

// MARK: - Sources (flux YouTube ou fichier téléchargé)

extension BeatSync {
    enum Source: Sendable { case remote(URL), local(URL) }

    /// Analyse fiable de l'extrait [from, to) d'un titre : seuls les morceaux utiles sont lus.
    static func analyze(_ src: Source, from: Double, to: Double) async -> Beats? {
        func fail(_ why: String) -> Beats? { Metrics.trace("· calage : \(why) [\(Int(from))–\(Int(to)) s]"); return nil }
        guard let head = await readHead(src) else { return fail("en-tête illisible") }
        guard let (initEnd, segs) = layout(head) else { return fail("pas d'index sidx") }
        let picked = segs.filter { $0.start + $0.duration > from && $0.start < to }
        guard let first = picked.first else { return fail("aucun morceau dans la zone (\(segs.count) morceaux, fin \(Int((segs.last?.start ?? 0) + (segs.last?.duration ?? 0))) s)") }
        var file = head.prefix(initEnd)
        for s in picked {
            guard let d = await read(src, head: head, from: s.offset, to: s.offset + s.size - 1) else { return fail("lecture du morceau \(s.offset)+\(s.size) impossible") }
            file.append(d)
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("beats-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard (try? file.write(to: tmp)) != nil, let (x, _) = await decode(tmp, maxSeconds: 40) else { return fail("décodage impossible (\(file.count) octets)") }
        // Le décodeur commence 0,036 s après le début annoncé du morceau (amorçage AAC, mesuré).
        guard let beats = analyzeReliable(x, t0: first.start + 0.036) else {
            let h = x.count / 2
            return fail("tempo pas fiable (tout \(analyze(x, t0: first.start)?.description ?? "-") · 1re moitié \(analyze(Array(x[..<h]), t0: first.start)?.description ?? "-") · 2e \(analyze(Array(x[h...]), t0: first.start)?.description ?? "-"))")
        }
        return beats
    }

    private static func readHead(_ src: Source) async -> Data? {
        switch src {
        case .remote(let url): return try? await HeadCache.shared.head(url)
        case .local(let url):
            guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? h.close() }
            return try? h.read(upToCount: Int(HeadCache.size))
        }
    }

    private static func read(_ src: Source, head: Data, from: Int64, to: Int64) async -> Data? {
        if to < Int64(head.count) { return head.subdata(in: Int(from)..<Int(to + 1)) }
        switch src {
        case .remote(let url): return try? await StreamResource.fetch(url, from: from, to: to)
        case .local(let url):
            guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? h.close() }
            try? h.seek(toOffset: UInt64(from))
            return try? h.read(upToCount: Int(to - from + 1))
        }
    }
}
