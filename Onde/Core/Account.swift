import Foundation
import SwiftUI
import WebKit
import CryptoKit
import Security
import os

/// Session du compte YouTube (facultative) : cookies gardés dans le trousseau de l'iPhone.
/// Le mot de passe est saisi uniquement sur la page de Google ; Onde ne le voit jamais.
enum YTAccount {
    private static let service = "onde.youtube.session"
    private static let memo = OSAllocatedUnfairLock<String?>(initialState: nil)
    private static let loaded = OSAllocatedUnfairLock(initialState: false)

    static var cookieHeader: String? {
        if !loaded.withLock({ $0 }) {
            let v = readKeychain()
            memo.withLock { $0 = v }
            loaded.withLock { $0 = true }
        }
        return memo.withLock { $0 }
    }

    static var isConnected: Bool { cookieHeader != nil }

    static func save(_ header: String) {
        let data = Data(header.utf8)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
        memo.withLock { $0 = header }
        loaded.withLock { $0 = true }
    }

    static func clear() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        SecItemDelete(q as CFDictionary)
        memo.withLock { $0 = nil }
        loaded.withLock { $0 = true }
    }

    private static func readKeychain() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    /// En-têtes d'une requête InnerTube authentifiée (cookies + SAPISIDHASH).
    static func authHeaders(origin: String) -> [String: String]? {
        guard let cookies = cookieHeader, let sapisid = cookieValue("SAPISID", in: cookies) ?? cookieValue("__Secure-3PAPISID", in: cookies) else { return nil }
        let ts = Int(Date().timeIntervalSince1970)
        let digest = Insecure.SHA1.hash(data: Data("\(ts) \(sapisid) \(origin)".utf8)).map { String(format: "%02x", $0) }.joined()
        return [
            "Cookie": cookies + "; SOCS=CAISAiAD",
            "Authorization": "SAPISIDHASH \(ts)_\(digest)",
            "X-Origin": origin,
            "X-Goog-AuthUser": "0",
        ]
    }

    static func cookieValue(_ name: String, in header: String) -> String? {
        for part in header.split(separator: ";") {
            let kv = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            if kv.count == 2, kv[0] == name { return String(kv[1]) }
        }
        return nil
    }
}

/// État du compte pour l'interface (Réglages › Compte YouTube).
@MainActor
final class AccountStore: ObservableObject {
    static let shared = AccountStore()
    @Published private(set) var connected = YTAccount.isConnected
    @Published private(set) var name = ""
    @Published private(set) var photo: URL?
    @Published private(set) var playlists: [Item] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published private(set) var importing = Set<String>()

    /// Playlist spéciale « Titres J'aime » du compte.
    static let likedItem = Item(id: "LM", kind: .playlist, title: "Titres « J'aime » YouTube", subtitle: "Tes titres aimés sur YouTube Music", thumb: nil, song: nil)

    func didLogin(cookieHeader: String) {
        YTAccount.save(cookieHeader)
        connected = true
        Task { await refresh() }
    }

    func refresh() async {
        guard connected else { return }
        loading = true
        error = nil
        if let info = try? await API.shared.accountInfo() {
            name = info.name
            photo = info.photo
        }
        do {
            let list = try await API.shared.accountPlaylists()
            playlists = [Self.likedItem] + list
        } catch {
            self.error = "Impossible de lire tes playlists. Reconnecte-toi si le problème continue."
        }
        loading = false
    }

    func signOut() {
        YTAccount.clear()
        connected = false
        name = ""
        photo = nil
        playlists = []
    }

    func isImported(_ item: Item) -> Bool { Library.shared.imported(item.id) != nil }

    func importPlaylist(_ item: Item) {
        guard !importing.contains(item.id) else { return }
        importing.insert(item.id)
        Task {
            defer { importing.remove(item.id) }
            guard let page = try? await API.shared.fullPlaylist(item.id, auth: true), !page.songs.isEmpty else {
                Library.shared.show("Playlist vide ou inaccessible")
                return
            }
            if let existing = Library.shared.imported(item.id) {
                Library.shared.replaceSongs(existing.id, with: page.songs)
            } else {
                let title = item.id == "LM" ? "J'aime (YouTube)" : (page.title.isEmpty ? item.title : page.title)
                Library.shared.create(name: title, songs: page.songs, sourceId: item.id)
            }
        }
    }
}

/// Page de connexion Google dans une vue web isolée (rien n'est partagé avec Safari).
struct YouTubeLoginView: UIViewRepresentable {
    var onDone: (String) -> Void

    static let loginURL = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&passive=true&continue=https%3A%2F%2Fmusic.youtube.com%2F")!

    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        web.navigationDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = .black
        web.load(URLRequest(url: Self.loginURL))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onDone: (String) -> Void
        private var finished = false
        init(onDone: @escaping (String) -> Void) { self.onDone = onDone }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !finished, let host = webView.url?.host, host.hasSuffix("youtube.com") else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.finished else { return }
                let yt = cookies.filter { $0.domain.hasSuffix("youtube.com") }
                guard yt.contains(where: { $0.name == "SAPISID" || $0.name == "__Secure-3PAPISID" }) else { return }
                self.finished = true
                let header = yt.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                DispatchQueue.main.async { self.onDone(header) }
            }
        }
    }
}
