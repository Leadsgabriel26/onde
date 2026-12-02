import Foundation

/// Accès souple à un JSON non typé (les réponses InnerTube sont très imbriquées).
struct J {
    let v: Any?

    init(_ v: Any?) { self.v = v }

    static func parse(_ data: Data) -> J {
        J(try? JSONSerialization.jsonObject(with: data))
    }

    subscript(_ key: String) -> J {
        J((v as? [String: Any])?[key])
    }

    subscript(_ index: Int) -> J {
        guard let a = v as? [Any], index >= 0, index < a.count else { return J(nil) }
        return J(a[index])
    }

    /// Chemin pointé : "a.b.0.c"
    func path(_ p: String) -> J {
        var cur = self
        for seg in p.split(separator: ".") {
            if let i = Int(seg) { cur = cur[i] } else { cur = cur[String(seg)] }
        }
        return cur
    }

    var array: [J] { (v as? [Any])?.map { J($0) } ?? [] }
    var string: String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }
    var int: Int? {
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s) }
        return nil
    }
    var double: Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }
    var exists: Bool { v != nil && !(v is NSNull) }

    /// Texte InnerTube : { simpleText } ou { runs: [{ text }] }
    var text: String {
        if let s = self["simpleText"].string { return s }
        return self["runs"].array.compactMap { $0["text"].string }.joined()
    }
}
