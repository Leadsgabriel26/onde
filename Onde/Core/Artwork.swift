import SwiftUI
import UIKit
import ImageIO
import os

/// Couleurs tirées d'une pochette : grille 3×3 (fond animé) + accent lisible.
struct Palette: Equatable {
    var mesh: [Color]      // 9 couleurs, de gauche à droite et de haut en bas
    var accent: Color
    var base: Color        // couleur dominante assombrie (fonds)

    static let fallback = Palette(
        mesh: [Color(hex: 0x1B2A3A), Color(hex: 0x14202E), Color(hex: 0x23314A),
               Color(hex: 0x0F1824), Color(hex: 0x1A2636), Color(hex: 0x121C29),
               Color(hex: 0x0B121B), Color(hex: 0x101A26), Color(hex: 0x0A1018)],
        accent: Theme.brand,
        base: Color(hex: 0x121A24)
    )
}

/// Images : téléchargement unique par URL, décodage + réduction hors du fil principal (ImageIO),
/// cache mémoire par paliers de taille, cache disque HTTP (URLCache), préchargement.
final class ImagePipeline: @unchecked Sendable {
    static let shared = ImagePipeline()

    private let memory = NSCache<NSString, UIImage>()
    private let palettes = NSCache<NSString, PaletteBox>()
    private let inflight = OSAllocatedUnfairLock(initialState: [String: Task<UIImage?, Never>]())
    private let session: URLSession

    final class PaletteBox { let p: Palette; init(_ p: Palette) { self.p = p } }

    static let buckets = [120, 240, 400, 544, 800, 1200]
    static func bucket(_ px: Int) -> Int { buckets.first { $0 >= px } ?? 1200 }

    init() {
        memory.totalCostLimit = 120 * 1024 * 1024
        let c = URLSessionConfiguration.default
        c.urlCache = URLCache(memoryCapacity: 16 * 1024 * 1024, diskCapacity: 300 * 1024 * 1024,
                              directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("onde-images"))
        c.requestCachePolicy = .returnCacheDataElseLoad
        c.httpMaximumConnectionsPerHost = 8
        session = URLSession(configuration: c)
    }

    /// Demande la bonne résolution aux serveurs d'images Google
    /// (y compris les variantes « =w60-c-h60-k-… » où la hauteur n'est pas collée à la largeur).
    static func resized(_ str: String, _ px: Int) -> String {
        var s = str
        guard s.contains("googleusercontent") || s.contains("ggpht"), let eq = s.lastIndex(of: "=") else { return s }
        var opts = String(s[s.index(after: eq)...])
        if opts.range(of: #"^s\d+"#, options: .regularExpression) != nil {
            opts = opts.replacingOccurrences(of: #"^s\d+"#, with: "s\(px)", options: .regularExpression)
        } else if opts.range(of: #"^w\d+"#, options: .regularExpression) != nil {
            opts = opts.replacingOccurrences(of: #"^w\d+"#, with: "w\(px)", options: .regularExpression)
                .replacingOccurrences(of: #"-h\d+"#, with: "-h\(px)", options: .regularExpression)
        } else {
            return s
        }
        s.replaceSubrange(s.index(after: eq)..., with: opts)
        return s
    }

    static func sized(_ url: URL, _ px: Int) -> URL { URL(string: resized(url.absoluteString, px)) ?? url }

    /// Identifiant de vidéo d'une miniature i.ytimg.com/vi/<id>/… (ou vi_webp).
    static func youTubeVideoId(_ s: String) -> String? {
        guard s.contains("ytimg.com/vi"),
              let r = s.range(of: #"/vi(_webp)?/[A-Za-z0-9_-]{11}/"#, options: .regularExpression) else { return nil }
        return s[r].split(separator: "/").last.map(String.init)
    }

    /// Miniatures vidéo : de la plus nette à la plus sûre. hqdefault (480×360) existe toujours,
    /// maxresdefault / hq720 (1280×720) seulement pour les vidéos HD.
    private static func candidates(_ url: URL, _ px: Int) -> [URL] {
        guard let id = youTubeVideoId(url.absoluteString) else { return [sized(url, px)] }
        let base = "https://i.ytimg.com/vi/\(id)/"
        let names = px <= 240 ? ["hqdefault.jpg"] : ["maxresdefault.jpg", "hq720.jpg", "sddefault.jpg", "hqdefault.jpg"]
        return names.compactMap { URL(string: base + $0) } + (url.query != nil ? [url] : [])
    }

    /// Variante vidéo qui a fonctionné, pour ne pas reprendre les essais (404) à chaque taille.
    private let bestVariant = OSAllocatedUnfairLock(initialState: [String: URL]())

    private func key(_ url: URL, _ b: Int) -> NSString { "\(url.absoluteString)#\(b)" as NSString }

    /// Image en mémoire à la taille demandée ou plus grande.
    func cached(_ url: URL, px: Int) -> UIImage? {
        let b = Self.bucket(px)
        for bb in Self.buckets where bb >= b {
            if let i = memory.object(forKey: key(url, bb)) { return i }
        }
        return nil
    }

    /// N'importe quelle taille en mémoire (affichée en attendant la bonne).
    func anyCached(_ url: URL) -> UIImage? {
        for bb in Self.buckets.reversed() {
            if let i = memory.object(forKey: key(url, bb)) { return i }
        }
        return nil
    }

    func image(_ url: URL, px: Int) async -> UIImage? {
        let b = Self.bucket(px)
        if let i = cached(url, px: b) { return i }
        let k = key(url, b)
        // Radio en direct : logo officiel embarqué dans l'app, aucun téléchargement.
        if let st = LiveRadio.station(imageURL: url) {
            let img = LiveRadio.render(st, px: b)
            memory.setObject(img, forKey: k, cost: b * b * 4)
            return img
        }
        let ks = k as String
        let task: Task<UIImage?, Never> = inflight.withLock { map in
            if let t = map[ks] { return t }
            let session = self.session
            let t = Task.detached(priority: .userInitiated) { [weak self] () -> UIImage? in
                let video = Self.youTubeVideoId(url.absoluteString)
                var list = Self.candidates(url, b)
                if let video, b > 240, let known = self?.bestVariant.withLock({ $0[video] }) {
                    list.removeAll { $0 == known }
                    list.insert(known, at: 0)
                }
                for u in list {
                    guard let (data, resp) = try? await session.data(from: u) else { continue }
                    if let h = resp as? HTTPURLResponse, h.statusCode != 200 { continue }
                    guard var img = Self.downsample(data, maxPixel: b, video: video != nil) else { continue }
                    // Images Google non carrées (clips 16:9) : le serveur les fait tenir dans w×h, donc le petit
                    // côté est trop court une fois recadré en carré → on redemande plus grand, une seule fois.
                    if video == nil, let cg = img.cgImage, cg.width != cg.height {
                        let short = min(cg.width, cg.height), long = max(cg.width, cg.height)
                        if Double(short) < Double(b) * 0.9, Double(long) >= Double(b) * 0.95 {
                            let want = min(2400, Int((Double(b) * Double(long) / Double(short)).rounded(.up)))
                            let big = Self.sized(url, want)
                            if big != u, let (d2, r2) = try? await session.data(from: big),
                               (r2 as? HTTPURLResponse)?.statusCode ?? 200 == 200,
                               let better = Self.downsample(d2, maxPixel: b, video: false) { img = better }
                        }
                    }
                    if let video, b > 240 { self?.bestVariant.withLock { $0[video] = u } }
                    return img
                }
                return nil
            }
            map[ks] = t
            return t
        }
        let img = await task.value
        inflight.withLock { _ = $0.removeValue(forKey: ks) }
        if let img {
            let cost = Int(img.size.width * img.size.height * img.scale * img.scale * 4)
            memory.setObject(img, forKey: k, cost: cost)
        }
        return img
    }

    func prefetch(_ urls: [URL], px: Int) {
        for u in urls where cached(u, px: px) == nil {
            Task.detached(priority: .utility) { _ = await self.image(u, px: px) }
        }
    }

    /// Décode directement à la taille voulue (bien moins de mémoire, défilement fluide).
    /// `maxPixel` vaut pour le petit côté : les pochettes sont affichées en carré (remplissage),
    /// une image 16:9 réduite par son grand côté perdrait presque la moitié de sa netteté.
    private static func downsample(_ data: Data, maxPixel: Int, video: Bool) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        var limit = maxPixel
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
           w > 0, h > 0 {
            let long = max(w, h), short = min(w, h)
            limit = min(long, Int((Double(maxPixel) * Double(long) / Double(short)).rounded(.up)))
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
        ]
        guard var cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        if video, cg.height > 0 {
            // Miniatures 4:3 de YouTube : on retire les bandes noires…
            if abs(Double(cg.width) / Double(cg.height) - 4.0 / 3.0) < 0.05 {
                let h = Double(cg.height) * 0.75
                if let c = cg.cropping(to: CGRect(x: 0, y: (Double(cg.height) - h) / 2, width: Double(cg.width), height: h)) { cg = c }
            }
            // …puis on garde le carré central, comme une pochette (écran verrouillé et couleurs compris).
            let side = min(cg.width, cg.height)
            if cg.width != cg.height,
               let c = cg.cropping(to: CGRect(x: (cg.width - side) / 2, y: (cg.height - side) / 2, width: side, height: side)) { cg = c }
        }
        return UIImage(cgImage: cg)
    }

    // MARK: - Palette

    func cachedPalette(_ url: URL) -> Palette? { palettes.object(forKey: url.absoluteString as NSString)?.p }

    func palette(_ url: URL) async -> Palette? {
        if let p = cachedPalette(url) { return p }
        let img: UIImage?
        if let c = anyCached(url) { img = c } else { img = await image(url, px: 120) }
        guard let cg = img?.cgImage else { return nil }
        let p = await Task.detached(priority: .userInitiated) { Self.extract(cg) }.value
        if let p { palettes.setObject(PaletteBox(p), forKey: url.absoluteString as NSString) }
        return p
    }

    private static func extract(_ cg: CGImage) -> Palette? {
        let n = 3
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        var mesh: [Color] = []
        var best: (score: CGFloat, h: CGFloat, s: CGFloat, b: CGFloat) = (-1, 0, 0, 0)
        var sumS: CGFloat = 0
        for i in 0..<(n * n) {
            let c = UIColor(red: CGFloat(px[i * 4]) / 255, green: CGFloat(px[i * 4 + 1]) / 255, blue: CGFloat(px[i * 4 + 2]) / 255, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            sumS += s
            let score = s * 0.7 + b * 0.3
            if score > best.score { best = (score, h, s, b) }
            // Fond : couleurs conservées mais assombries pour un texte blanc toujours lisible.
            mesh.append(Color(uiColor: UIColor(hue: h, saturation: min(1, s * 1.15), brightness: 0.16 + b * 0.5, alpha: 1)))
        }
        let gray = sumS / CGFloat(n * n) < 0.12
        let accent: Color = gray
            ? Color(white: 0.92)
            : Color(uiColor: UIColor(hue: best.h, saturation: max(0.35, min(0.75, best.s)), brightness: max(0.88, best.b), alpha: 1))
        let base = Color(uiColor: UIColor(hue: best.h, saturation: gray ? 0 : min(0.7, best.s), brightness: 0.18, alpha: 1))
        // CGContext a l'origine en bas : on remet les rangées dans l'ordre haut → bas.
        let ordered = (0..<n).reversed().flatMap { r in mesh[(r * n)..<(r * n + n)] }
        return Palette(mesh: Array(ordered), accent: accent, base: base)
    }
}

/// Image de pochette, à la bonne résolution, sans clignotement (lecture synchrone du cache à l'init).
struct Artwork: View {
    let url: URL?
    var size: CGFloat = 160          // taille d'affichage (points), pour choisir la résolution
    var radius: CGFloat = 8
    var icon: String = "music.note"

    @State private var image: UIImage?
    @State private var loaded: URL?
    @State private var loadedBucket = 0

    /// Résolution voulue (pixels, écran 3x) ; jamais calculée sur une taille nulle de mise en page.
    private var bucket: Int { ImagePipeline.bucket(Int(max(size, 40) * 3)) }

    init(url: URL?, size: CGFloat = 160, radius: CGFloat = 8, icon: String = "music.note") {
        self.url = url
        self.size = size
        self.radius = radius
        self.icon = icon
        let b = ImagePipeline.bucket(Int(max(size, 40) * 3))
        if let url, let img = ImagePipeline.shared.cached(url, px: b) {
            _image = State(initialValue: img)
            _loaded = State(initialValue: url)
            _loadedBucket = State(initialValue: b)
        } else if let url {
            _image = State(initialValue: ImagePipeline.shared.anyCached(url))
        }
    }

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Theme.placeholder)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .transition(.opacity)
                } else if !icon.isEmpty {
                    Image(systemName: icon)
                        .font(.system(size: max(14, min(44, size * 0.28)), weight: .medium))
                        .foregroundStyle(.white.opacity(0.28))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                // Liseré seulement sur les pochettes arrondies (pas sur les photos bord à bord).
                if radius > 0 {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(.white.opacity(0.06), lineWidth: 0.5)
                }
            }
            // Relancé si l'adresse change ET si la vue grandit (mini-lecteur → grande pochette) :
            // on ne reste jamais sur une version basse définition.
            .task(id: "\(url?.absoluteString ?? "")#\(bucket)") {
                let b = bucket
                guard let url else { image = nil; loaded = nil; loadedBucket = 0; return }
                if loaded == url, loadedBucket >= b, image != nil { return }
                if let c = ImagePipeline.shared.cached(url, px: b) { image = c; loaded = url; loadedBucket = b; return }
                if loaded != url { image = ImagePipeline.shared.anyCached(url) }
                let img = await ImagePipeline.shared.image(url, px: b)
                guard !Task.isCancelled, let img else { return }
                if image == nil {
                    withAnimation(.easeOut(duration: 0.22)) { image = img }
                } else {
                    image = img
                }
                loaded = url
                loadedBucket = b
            }
    }
}

/// Photo d'artiste ronde.
struct ArtistAvatar: View {
    let url: URL?
    var size: CGFloat = 120
    var body: some View {
        Artwork(url: url, size: size, radius: size / 2, icon: "person.fill")
            .frame(width: size, height: size)
    }
}
