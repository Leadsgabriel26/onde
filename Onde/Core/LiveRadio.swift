import AVFoundation
import SwiftUI
import UIKit

/// Une vraie radio en direct (flux Icecast / HLS officiel).
struct LiveStation: Identifiable, Hashable {
    let id: String
    let name: String
    let tagline: String
    let url: URL
    let top: UInt32
    let bottom: UInt32
    var darkText = false

    var songId: String { "live:" + id }
    var song: Song {
        Song(id: songId, title: name, artists: [ArtistRef(name: tagline)], album: nil, albumId: nil,
             duration: 0, thumb: URL(string: "onde-radio://\(id)"))
    }
}

extension Song {
    /// Radio en direct (pas de durée, pas de paroles, pas d'AutoMix).
    var isLive: Bool { id.hasPrefix("live:") }
}

/// Catalogue des radios, rangé comme la page Radio d'Apple Music.
enum LiveRadio {
    struct Section: Identifiable {
        let id: String
        let title: String
        let stations: [String]
    }

    private static func s(_ id: String, _ name: String, _ tagline: String, _ url: String,
                          _ top: UInt32, _ bottom: UInt32, dark: Bool = false) -> LiveStation {
        LiveStation(id: id, name: name, tagline: tagline, url: URL(string: url)!, top: top, bottom: bottom, darkText: dark)
    }

    static let all: [LiveStation] = [
        s("nrj", "NRJ", "Les hits du moment", "https://streaming.nrjaudio.fm/oumvmk8fnozc", 0xF0142D, 0x8A0010),
        s("skyrock", "Skyrock", "Rap et R&B", "https://icecast.skyrock.net/s/natio_mp3_128k", 0x26262B, 0xE2001A),
        s("cherie", "Chérie FM", "Love songs", "https://streaming.nrjaudio.fm/ou2n2epw5hs7", 0xF0388C, 0x9C0A55),
        s("fun", "Fun Radio", "Dance et électro", "https://streaming-ice.audiomeans.fr/rtl/feed-funradio-mp3-128", 0xF107A3, 0x6A1BD8),
        s("nostalgie", "Nostalgie", "Les plus grands tubes", "https://streaming.nrjaudio.fm/oug7girb92oc", 0xFFB000, 0xE0561B),
        s("rfm", "RFM", "Le meilleur de la musique", "https://stream.rfm.fr/rfm.mp3", 0xFF5A1F, 0xC2185B),
        s("europe2", "Europe 2", "Pop et rock", "https://europe2.lmn.fm/europe2.mp3", 0x3A3A3F, 0x0B0B0D),
        s("rtl2", "RTL2", "Pop-rock", "https://streaming-ice.audiomeans.fr/rtl/feed-rtl2-mp3-128", 0xD7162B, 0x3B0A12),
        s("generations", "Générations", "Hip-hop", "https://generationfm.ice.infomaniak.ch/generationfm-high.mp3", 0x1C1C1E, 0xD6001C),
        s("mouv", "Mouv'", "Rap et cultures urbaines", "https://icecast.radiofrance.fr/mouv-hifi.aac", 0x1E1E24, 0xFF2E63),
        s("genrapus", "Générations Rap US", "Rap US", "https://generationfm-underground.ice.infomaniak.ch/generationfm-underground-high.mp3", 0x2C2C30, 0x8E0E1E),
        s("genrnb", "Générations R&B", "R&B", "https://generationfm-slowjam.ice.infomaniak.ch/generationfm-slowjam-high.mp3", 0x5B2A86, 0xC2185B),
        s("skyklassiks", "Skyrock Klassiks", "Les classiques du rap", "https://icecast.skyrock.net/s/klassiks_aac_64k", 0x2A2A2E, 0x7B1FA2),
        s("power105", "Power 105.1", "Hip-hop New York", "https://stream.revma.ihrhls.com/zc1481", 0x0A0A0C, 0x0044CC),
        s("nrjhits", "NRJ Hits", "Que des hits", "https://streaming.nrjaudio.fm/ou7xugf3s5gi", 0xFF3B30, 0xFF8A00),
        s("voltage", "Voltage", "Hits et électro", "https://start-voltage.ice.infomaniak.ch/start-voltage-high.mp3", 0x00A3E0, 0x004E92),
        s("fg", "Radio FG", "Musique électronique", "https://radiofg.impek.com/fg", 0x0D0D10, 0x00B3E3),
        s("latina", "Latina", "Rythmes latinos", "https://start-latina.ice.infomaniak.ch/start-latina-high.mp3", 0xE63946, 0xF4A261),
        s("tropiques", "Tropiques FM", "Zouk, afro, kompa", "https://listen.radioking.com/radio/8916/stream/19088", 0xFF6F00, 0xFFB300),
        s("beur", "Beur FM", "Musiques du Maghreb", "https://beurfm.ice.infomaniak.ch/beurfm-high.mp3", 0x14A05A, 0x05502C),
        s("nova", "Radio Nova", "Grand mix", "https://novazz.ice.infomaniak.ch/novazz-128.mp3", 0x242428, 0x000000),
        s("fip", "FIP", "Éclectique", "https://icecast.radiofrance.fr/fip-hifi.aac", 0xE2007A, 0x7A1C6E),
        s("ouifm", "OÜI FM", "Rock", "https://ouifm.ice.infomaniak.ch/ouifm-high.mp3", 0x1A1A1D, 0xC1121F),
        s("meuh", "Radio Meuh", "Groove et soul", "https://radiomeuh.ice.infomaniak.ch/radiomeuh-128.mp3", 0xF2C14E, 0xB5832A, dark: true),
        s("jazz", "Jazz Radio", "Jazz et soul", "https://jazz-wr04.ice.infomaniak.ch/jazz-wr04-128.mp3", 0x2B2620, 0xB08D57),
        s("tsf", "TSF Jazz", "100 % jazz", "https://tsfjazz.ice.infomaniak.ch/tsfjazz-high.mp3", 0x111111, 0xB3121C),
        s("classique", "Radio Classique", "Musique classique", "https://radioclassique.ice.infomaniak.ch/radioclassique-high.mp3", 0x7A0B14, 0x2E0508),
        s("rire", "Rire & Chansons", "Humour", "https://streaming.nrjaudio.fm/ousguym4z85f", 0xFFD60A, 0xFF9F0A, dark: true),
        s("inter", "France Inter", "Info, culture, musique", "https://icecast.radiofrance.fr/franceinter-hifi.aac", 0xE3051B, 0x8C0B17),
        s("franceinfo", "franceinfo", "L'info en continu", "https://icecast.radiofrance.fr/franceinfo-hifi.aac", 0xFFCC00, 0xF29100, dark: true),
        s("rtl", "RTL", "Info et divertissement", "https://streaming-ice.audiomeans.fr/rtl/feed-rtl-mp3-128", 0xE2001A, 0x1A1A1A),
        s("europe1", "Europe 1", "Info et débats", "https://europe1.lmn.fm/europe1.mp3", 0x0055A4, 0xD7001F),
        s("rmc", "RMC", "Info, talk, sport", "https://audio.bfmtv.com/rmcradio_128.mp3", 0x0A2A66, 0x0066CC),
        s("bfm", "BFM Business", "Économie", "https://audio.bfmtv.com/bfmradio_128.mp3", 0x00305E, 0x0078C8),
        s("sud", "Sud Radio", "Talk", "https://ice.creacast.com/sudradio_aac", 0xF18A00, 0xC04A00),
        s("culture", "France Culture", "Savoirs et idées", "https://icecast.radiofrance.fr/franceculture-hifi.aac", 0x7A2BD0, 0x3A0F73),
        s("musique", "France Musique", "Classique et jazz", "https://icecast.radiofrance.fr/francemusique-hifi.aac", 0xB5179E, 0x5B0B50),
    ]

    static let sections: [Section] = [
        Section(id: "top", title: "Les plus écoutées", stations: ["nrj", "skyrock", "cherie", "fun", "nostalgie", "rfm", "europe2", "rtl2"]),
        Section(id: "rap", title: "Rap et R&B", stations: ["skyrock", "generations", "mouv", "genrapus", "genrnb", "skyklassiks", "power105"]),
        Section(id: "hits", title: "Hits et électro", stations: ["nrj", "nrjhits", "fun", "voltage", "fg", "europe2"]),
        Section(id: "world", title: "Afro, latino et soleil", stations: ["tropiques", "latina", "beur", "nova"]),
        Section(id: "chill", title: "Détente, jazz et soul", stations: ["fip", "meuh", "jazz", "tsf", "classique", "cherie", "nostalgie", "ouifm"]),
        Section(id: "talk", title: "Info et humour", stations: ["franceinfo", "inter", "rtl", "europe1", "rmc", "rire", "bfm", "sud", "culture", "musique"]),
    ]

    private static let byId: [String: LiveStation] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    static func station(_ id: String) -> LiveStation? { byId[id] }

    /// Station d'un titre « live:xxx ».
    static func station(songId: String) -> LiveStation? {
        guard songId.hasPrefix("live:") else { return nil }
        return byId[String(songId.dropFirst(5))]
    }

    /// Station de l'adresse d'image « onde-radio://xxx ».
    static func station(imageURL: URL) -> LiveStation? {
        guard imageURL.scheme == "onde-radio", let h = imageURL.host else { return nil }
        return byId[h]
    }

    // MARK: - Visuel

    /// Pochette de la station : dégradé à ses couleurs et son nom, dessinés sur l'iPhone (instantané, net à toute taille).
    static func render(_ st: LiveStation, px: Int) -> UIImage {
        let size = CGSize(width: px, height: px)
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = true
        // Logo officiel de la radio, embarqué dans l'app (aucun réseau).
        if let logo = UIImage(named: "radio-\(st.id)") {
            return UIGraphicsImageRenderer(size: size, format: f).image { _ in
                logo.draw(in: CGRect(origin: .zero, size: size))
            }
        }
        return UIGraphicsImageRenderer(size: size, format: f).image { ctx in
            let cg = ctx.cgContext
            let colors = [UIColor(hex: st.top).cgColor, UIColor(hex: st.bottom).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                cg.drawLinearGradient(g, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }
            let fg = st.darkText ? UIColor(white: 0.08, alpha: 1) : UIColor.white
            // Ondes radio en filigrane.
            let wave = UIImage(systemName: "dot.radiowaves.left.and.right",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: size.width * 0.42, weight: .semibold))?
                .withTintColor(fg.withAlphaComponent(0.12), renderingMode: .alwaysOriginal)
            if let wave {
                let w = wave.size
                wave.draw(in: CGRect(x: size.width * 0.98 - w.width, y: size.height * 0.04, width: w.width, height: w.height))
            }
            // Nom : le plus grand possible sur deux lignes au maximum.
            let pad = size.width * 0.1
            let box = CGRect(x: pad, y: pad, width: size.width - pad * 2, height: size.height - pad * 2)
            let para = NSMutableParagraphStyle()
            para.alignment = .left
            para.lineBreakMode = .byWordWrapping
            para.lineHeightMultiple = 0.88
            var pt = size.width * (st.name.count <= 4 ? 0.3 : st.name.count <= 9 ? 0.2 : 0.16)
            var attrs: [NSAttributedString.Key: Any] = [:]
            var rect = CGRect.zero
            while pt > 8 {
                let base = UIFont.systemFont(ofSize: pt, weight: .heavy)
                let font = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: pt) } ?? base
                attrs = [.font: font, .foregroundColor: fg, .paragraphStyle: para, .kern: -pt * 0.02]
                rect = (st.name as NSString).boundingRect(with: CGSize(width: box.width, height: .greatestFiniteMagnitude),
                                                         options: [.usesLineFragmentOrigin], attributes: attrs, context: nil)
                let words = st.name.split(separator: " ").map(String.init)
                let widest = words.map { ($0 as NSString).size(withAttributes: attrs).width }.max() ?? 0
                if rect.height <= box.height * 0.6, widest <= box.width { break }
                pt *= 0.92
            }
            (st.name as NSString).draw(with: CGRect(x: box.minX, y: box.maxY - rect.height, width: box.width, height: rect.height),
                                       options: [.usesLineFragmentOrigin], attributes: attrs, context: nil)
        }
    }
}

private extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// Titre en cours annoncé par la radio (métadonnées ICY « Artiste - Titre »).
final class LiveMetadata: NSObject, AVPlayerItemMetadataOutputPushDelegate {
    private let onTitle: (String) -> Void
    init(onTitle: @escaping (String) -> Void) { self.onTitle = onTitle }

    /// Enlève les codes techniques collés au titre (« §7787157 », « [12345] »…).
    static func clean(_ raw: String) -> String {
        var t = raw
        for pat in [#"\s*§\s*\d+"#, #"\s*[\[(]\d{3,}[\])]"#, #"\s*#\d{4,}"#] {
            t = t.replacingOccurrences(of: pat, with: "", options: .regularExpression)
        }
        return t.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–")))
    }

    /// Les radios envoient parfois des codes de pub (« 836427 - 836427 »), leur nom ou rien :
    /// on ne garde qu'un vrai « Artiste - Titre ».
    static func isSongTitle(_ t: String) -> Bool {
        guard t.count > 2, t.count < 140 else { return false }
        let letters = t.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        let digits = t.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }.count
        guard letters >= 3, digits * 2 < letters else { return false }
        let parts = t.components(separatedBy: " - ").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        if parts.count == 2, parts[0] == parts[1] || parts[0].isEmpty || parts[1].isEmpty { return false }
        return true
    }

    func metadataOutput(_ output: AVPlayerItemMetadataOutput, didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup],
                        from track: AVPlayerItemTrack?) {
        for g in groups {
            for item in g.items {
                let key = (item.identifier?.rawValue ?? "") + " " + ((item.key as? String) ?? "")
                guard key.lowercased().contains("title") || item.commonKey == .commonKeyTitle else { continue }
                Task {
                    guard let v = try? await item.load(.stringValue) else { return }
                    let t = Self.clean(v)
                    guard Self.isSongTitle(t) else { return }
                    await MainActor.run { self.onTitle(t) }
                }
                return
            }
        }
    }
}
