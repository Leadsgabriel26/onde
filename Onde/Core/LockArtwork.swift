import AVFoundation
import MediaPlayer
import UIKit
import os

/// Pochette plein écran de l'écran verrouillé (iOS 26+), comme Apple Music.
///
/// iOS n'affiche la pochette en fond d'écran que si l'app fournit une « pochette animée » 3:4 :
/// une courte vidéo locale qui boucle. YouTube n'en a pas, donc on la fabrique à partir de la pochette
/// (recadrée en 3:4, zoom très lent aller-retour pour une boucle sans saut).
/// La vidéo n'est créée que lorsque iOS la demande (écran verrouillé affiché), puis gardée en cache.
@available(iOS 26.0, *)
final class LockArtwork: @unchecked Sendable {
    static let shared = LockArtwork()

    private let dir: URL
    private let queue = DispatchQueue(label: "onde.lockart", qos: .userInitiated)
    private let current = OSAllocatedUnfairLock<(id: String, art: MPMediaItemAnimatedArtwork)?>(initialState: nil)

    static let version = 1
    private static let seconds = 8.0
    private static let fps: Int32 = 24

    init() {
        dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("onde-lockart")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    static var supported: Bool {
        MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys.contains(MPNowPlayingInfoProperty3x4AnimatedArtwork)
    }

    /// Pochette animée 3:4 pour ce titre (même objet tant que le titre ne change pas).
    func artwork(songId: String, image: UIImage) -> MPMediaItemAnimatedArtwork {
        let artID = "onde-\(songId)-v\(Self.version)"
        if let c = current.withLock({ $0 }), c.id == artID { return c.art }
        let art = MPMediaItemAnimatedArtwork(
            artworkID: artID,
            previewImageRequestHandler: { size, completion in
                completion(Self.frame(image, size: Self.target(size), zoom: 1))
            },
            videoAssetFileURLRequestHandler: { [weak self] size, completion in
                guard let self else { completion(nil); return }
                self.video(id: artID, image: image, size: Self.target(size), completion: completion)
            }
        )
        current.withLock { $0 = (artID, art) }
        return art
    }

    #if DEBUG
    func debugRender(songId: String, image: UIImage, size: CGSize) {
        video(id: "onde-\(songId)-v\(Self.version)", image: image, size: Self.target(size)) { url in
            Metrics.log("lockart fichier : \(url?.path ?? "nil")")
        }
    }
    #endif

    // MARK: - Fabrication

    /// Taille demandée par iOS, en 3:4, paire (H.264) et plafonnée (encodage rapide, pochette ≤ 1200 px).
    private static func target(_ s: CGSize) -> CGSize {
        var w = s.width > 0 ? s.width : 900, h = s.height > 0 ? s.height : 1200
        if abs(w / h - 0.75) > 0.02 { w = h * 0.75 }
        let k = min(1, 1440 / h)
        w = (w * k / 2).rounded() * 2
        h = (h * k / 2).rounded() * 2
        return CGSize(width: w, height: h)
    }

    /// Pochette qui remplit le cadre (recadrage centré), avec un zoom donné.
    private static func frame(_ image: UIImage, size: CGSize, zoom: CGFloat) -> UIImage {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = true
        return UIGraphicsImageRenderer(size: size, format: f).image { _ in
            draw(image, in: size, zoom: zoom)
        }
    }

    private static func draw(_ image: UIImage, in size: CGSize, zoom: CGFloat) {
        let iw = image.size.width, ih = image.size.height
        guard iw > 0, ih > 0 else { return }
        let fill = max(size.width / iw, size.height / ih) * zoom
        let w = iw * fill, h = ih * fill
        image.draw(in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
    }

    private func video(id: String, image: UIImage, size: CGSize, completion: @escaping (URL?) -> Void) {
        let url = dir.appendingPathComponent("\(id)-\(Int(size.width))x\(Int(size.height)).mp4")
        queue.async {
            if FileManager.default.fileExists(atPath: url.path) { completion(url); return }
            let t0 = CFAbsoluteTimeGetCurrent()
            let ok = Self.render(image, size: size, to: url)
            Metrics.log("écran verrouillé : pochette animée \(Int(size.width))×\(Int(size.height)) \(ok ? "prête" : "échec") en \(Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)) ms")
            completion(ok ? url : nil)
            self.trim()
        }
    }

    private static func render(_ image: UIImage, size: CGSize, to url: URL) -> Bool {
        let tmp = url.deletingPathExtension().appendingPathExtension("tmp.mp4")
        try? FileManager.default.removeItem(at: tmp)
        guard let writer = try? AVAssetWriter(outputURL: tmp, fileType: .mp4) else { return false }
        let w = Int(size.width), h = Int(size.height)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 2_500_000, AVVideoMaxKeyFrameIntervalKey: 48],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h,
        ])
        guard writer.canAdd(input) else { return false }
        writer.add(input)
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)

        // Image source réduite une fois pour toutes (dessin rapide à chaque image).
        let src = frame(image, size: CGSize(width: size.width * 1.08, height: size.height * 1.08), zoom: 1)
        let frames = Int(seconds * Double(fps))
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData { usleep(2000) }
            guard let pool = adaptor.pixelBufferPool else { break }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let pb else { break }
            CVPixelBufferLockBaseAddress(pb, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8,
                                   bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
               let cg = src.cgImage {
                // Zoom 1.00 → 1.06 → 1.00 (cosinus) : la boucle se raccorde sans saut.
                let t = Double(i) / Double(frames)
                let zoom = 1 + 0.06 * (1 - cos(2 * .pi * t)) / 2
                let fw = Double(w) * zoom, fh = Double(h) * zoom
                ctx.interpolationQuality = .high
                ctx.draw(cg, in: CGRect(x: (Double(w) - fw) / 2, y: (Double(h) - fh) / 2, width: fw, height: fh))
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { try? FileManager.default.removeItem(at: tmp); return false }
        try? FileManager.default.removeItem(at: url)
        return (try? FileManager.default.moveItem(at: tmp, to: url)) != nil
    }

    /// Garde les 40 dernières vidéos (≈ 1–2 Mo chacune).
    private func trim() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        guard files.count > 40 else { return }
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        sorted.dropFirst(40).forEach { try? fm.removeItem(at: $0) }
    }
}
