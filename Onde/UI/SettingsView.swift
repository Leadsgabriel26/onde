import SwiftUI
import UIKit

// MARK: - Réglages

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var account = AccountStore.shared
    @ObservedObject private var library = Library.shared
    @State private var editTaste = false
    @State private var cacheCleared = false
    @AppStorage(Player.normalizeKey) private var normalize = false
    @AppStorage(Player.automixKey) private var automix = true
    @AppStorage(Player.automixSecondsKey) private var automixSeconds = 6.0
    @ObservedObject private var downloads = Downloads.shared
    @State private var confirmRemoveDownloads = false
    @State private var path: [String] = {
        #if DEBUG
        if let p = ProcessInfo.processInfo.environment["ONDE_SETTINGS_PAGE"] { return [p] }
        #endif
        return []
    }()

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section {
                    NavigationLink {
                        YouTubeAccountView()
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIcon(symbol: "play.rectangle.fill", color: Color(hex: 0xFF3B4E))
                            Text("Compte YouTube").lineLimit(1).layoutPriority(1)
                            Spacer(minLength: 8)
                            Text(account.connected ? (account.name.isEmpty ? "Connecté" : account.name) : "Non connecté")
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    NavigationLink {
                        ImportView()
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIcon(symbol: "square.and.arrow.down", color: Color(hex: 0x7A5CFF))
                            Text("Importer une playlist")
                        }
                    }
                } footer: {
                    Text("YouTube, Soundiiz, une liste de titres ou tes artistes préférés.")
                }

                Section {
                    Button { editTaste = true } label: {
                        HStack(spacing: 12) {
                            SettingsIcon(symbol: "slider.horizontal.3", color: Theme.brand)
                            Text("Mes styles et artistes").foregroundStyle(.white)
                        }
                    }
                }

                Section {
                    Toggle(isOn: $automix) {
                        HStack(spacing: 12) {
                            SettingsIcon(symbol: "wand.and.stars", color: Color(hex: 0xFF3B7F))
                            Text("AutoMix")
                        }
                    }
                    .tint(Theme.brand)
                    if automix {
                        Picker(selection: $automixSeconds) {
                            Text("3 s").tag(3.0)
                            Text("6 s").tag(6.0)
                            Text("9 s").tag(9.0)
                            Text("12 s").tag(12.0)
                        } label: {
                            HStack(spacing: 12) {
                                SettingsIcon(symbol: "waveform.path", color: Color(hex: 0xFF3B7F))
                                Text("Durée du fondu")
                            }
                        }
                    }
                    Toggle(isOn: $normalize) {
                        HStack(spacing: 12) {
                            SettingsIcon(symbol: "speaker.wave.2.fill", color: Color(hex: 0xFF8A3D))
                            Text("Égaliser le volume")
                        }
                    }
                    .tint(Theme.brand)
                    .onChange(of: normalize) { _, _ in Player.shared.volumeSettingChanged() }
                } header: {
                    Text("Son")
                } footer: {
                    Text((automix ? "AutoMix : la fin du titre s'efface doucement et le suivant monte en fondu. " : "")
                         + (normalize ? "Les titres très forts sont baissés au niveau des autres."
                                   : "Chaque titre est joué à son volume d'origine, sans retouche."))
                }

                Section {
                    HStack(spacing: 12) {
                        SettingsIcon(symbol: "arrow.down.circle.fill", color: Theme.brand)
                        Text("Téléchargés")
                        Spacer()
                        Text(downloads.songs.isEmpty ? "Aucun" : "\(titres(downloads.songs.count)) · \(ByteCountFormatter.string(fromByteCount: downloads.bytes, countStyle: .file))")
                            .foregroundStyle(.secondary)
                    }
                    if !downloads.songs.isEmpty {
                        Button(role: .destructive) { confirmRemoveDownloads = true } label: {
                            HStack(spacing: 12) {
                                SettingsIcon(symbol: "trash", color: .red)
                                Text("Supprimer les téléchargements").foregroundStyle(.red)
                            }
                        }
                        .confirmationDialog("Supprimer tous les titres téléchargés ?", isPresented: $confirmRemoveDownloads, titleVisibility: .visible) {
                            Button("Supprimer", role: .destructive) { downloads.removeAll() }
                        }
                    }
                    Button { clearCaches() } label: {
                        HStack(spacing: 12) {
                            SettingsIcon(symbol: cacheCleared ? "checkmark" : "internaldrive", color: .gray)
                            Text(cacheCleared ? "Cache vidé" : "Vider le cache").foregroundStyle(.white)
                        }
                    }
                    Button { library.clearHistory() } label: {
                        HStack(spacing: 12) {
                            SettingsIcon(symbol: "clock.arrow.circlepath", color: .gray)
                            Text("Effacer l'historique d'écoute").foregroundStyle(.white)
                        }
                    }
                } header: {
                    Text("Stockage")
                }

                Section {
                    HStack {
                        Text("Version")
                        Spacer()
                        Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0").foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("Catalogue : YouTube Music · Paroles : LRCLIB")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Réglages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }.fontWeight(.semibold)
                }
            }
            .sheet(isPresented: $editTaste) {
                OnboardingView(editing: true).presentationBackground(Theme.background)
            }
            .navigationDestination(for: String.self) { page in
                if page == "import" { ImportView() } else { YouTubeAccountView() }
            }
        }
        .tint(Theme.brand)
        .preferredColorScheme(.dark)
    }

    private func clearCaches() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        for name in ["onde-pages", "onde-images"] {
            try? FileManager.default.removeItem(at: caches.appendingPathComponent(name))
        }
        withAnimation { cacheCleared = true }
    }
}

private struct SettingsIcon: View {
    let symbol: String
    let color: Color
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 29, height: 29)
            .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

// MARK: - Compte YouTube

struct YouTubeAccountView: View {
    @ObservedObject private var account = AccountStore.shared
    @ObservedObject private var library = Library.shared
    @State private var showLogin: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["ONDE_SETTINGS_LOGIN"] == "1"
        #else
        return false
        #endif
    }()
    @State private var confirmSignOut = false

    var body: some View {
        Form {
            if account.connected {
                Section {
                    HStack(spacing: 14) {
                        ArtistAvatar(url: account.photo, size: 48)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.name.isEmpty ? "Compte YouTube" : account.name).font(.system(size: 17, weight: .semibold))
                            Text("Connecté").font(.system(size: 13)).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    if account.loading && account.playlists.isEmpty {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    }
                    ForEach(account.playlists) { p in
                        AccountPlaylistRow(item: p)
                    }
                    if let e = account.error {
                        Text(e).font(.system(size: 13)).foregroundStyle(.orange)
                    }
                } header: {
                    Text("Tes playlists")
                } footer: {
                    Text("Ajoute celles que tu veux retrouver dans ta bibliothèque. Une playlist déjà ajoutée se met à jour d'un appui.")
                }

                Section {
                    NavigationLink("Importer une playlist") { ImportView() }
                }

                Section {
                    Button("Se déconnecter", role: .destructive) { confirmSignOut = true }
                }
            } else {
                Section {
                    VStack(spacing: 12) {
                        Image(systemName: "play.rectangle.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(Color(hex: 0xFF3B4E))
                        Text("Retrouve tes playlists")
                            .font(.system(size: 18, weight: .bold))
                        Text("Connecte ton compte YouTube pour voir tes playlists, même privées, et tes titres « J'aime ».")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button {
                            showLogin = true
                        } label: {
                            Text("Se connecter avec Google")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .background(.white, in: Capsule())
                        }
                        .buttonStyle(PressStyle())
                        .padding(.top, 4)
                    }
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                } footer: {
                    Text("La connexion se fait sur la page officielle de Google : Onde ne voit jamais ton mot de passe. La session reste uniquement sur cet iPhone et tu peux te déconnecter à tout moment.")
                }

                Section {
                    NavigationLink("Importer une playlist") { ImportView() }
                } footer: {
                    Text("Sans connexion : colle le lien d'une playlist publique ou « non répertoriée ».")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle("Compte YouTube")
        .navigationBarTitleDisplayMode(.inline)
        .task { if account.connected && account.playlists.isEmpty { await account.refresh() } }
        .refreshable { await account.refresh() }
        .sheet(isPresented: $showLogin) {
            NavigationStack {
                YouTubeLoginView { header in
                    showLogin = false
                    account.didLogin(cookieHeader: header)
                }
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Connexion")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Annuler") { showLogin = false } }
                }
            }
            .preferredColorScheme(.dark)
        }
        .confirmationDialog("Se déconnecter de YouTube ?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Se déconnecter", role: .destructive) { account.signOut() }
        } message: {
            Text("Les playlists déjà ajoutées restent dans ta bibliothèque.")
        }
    }
}

private struct AccountPlaylistRow: View {
    let item: Item
    @ObservedObject private var account = AccountStore.shared
    @ObservedObject private var library = Library.shared

    var body: some View {
        let added = library.imported(item.id) != nil
        let busy = account.importing.contains(item.id)
        HStack(spacing: 12) {
            Group {
                if item.id == "LM" {
                    ZStack {
                        Theme.brandGradient
                        Image(systemName: "star.fill").foregroundStyle(.white)
                    }
                } else {
                    Artwork(url: item.thumb, size: 44, radius: 0, icon: "music.note.list")
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.system(size: 15, weight: .medium)).lineLimit(1)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            Button {
                account.importPlaylist(item)
            } label: {
                Group {
                    if busy {
                        ProgressView().controlSize(.small)
                    } else if added {
                        Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .bold))
                    } else {
                        Text("Ajouter").font(.system(size: 13, weight: .semibold))
                    }
                }
                .foregroundStyle(added ? Theme.secondary : Color.black)
                .frame(minWidth: added || busy ? 32 : 70, minHeight: 30)
                .background(added || busy ? AnyShapeStyle(Color.white.opacity(0.1)) : AnyShapeStyle(Color.white), in: Capsule())
                .contentTransition(.opacity)
            }
            .buttonStyle(.plain)
            .animation(Theme.snappy, value: added)
            .animation(Theme.snappy, value: busy)
        }
    }
}

// MARK: - Importer une playlist (lien YouTube, Soundiiz, liste, artistes)

struct ImportView: View {
    @ObservedObject private var library = Library.shared
    @State private var link = ""
    @State private var pasted = ""
    @State private var artists = ""
    @State private var showFile = false
    @State private var busy = false
    @State private var progress: (Int, Int)?
    @State private var message: String?
    @State private var ok = false

    var body: some View {
        Form {
            if busy || message != nil {
                Section {
                    if busy {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(progress.map { "Recherche des titres… \($0.0)/\($0.1)" } ?? "Import en cours…")
                                .font(.system(size: 14, weight: .medium))
                            if let p = progress { ProgressView(value: Double(p.0), total: Double(max(1, p.1))).tint(Theme.brand) } else { ProgressView() }
                        }
                        .padding(.vertical, 4)
                    } else if let m = message {
                        Label(m, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(ok ? Color.green : Color.orange)
                    }
                }
            }

            Section {
                HStack(spacing: 10) {
                    TextField("Lien de la playlist", text: $link)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .onSubmit(importLink)
                    if link.isEmpty {
                        Button("Coller") { if let s = UIPasteboard.general.string { link = s } }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.brand)
                            .buttonStyle(.borderless)
                    }
                }
                Button("Importer le lien", action: importLink)
                    .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty || busy)
            } header: {
                Text("Lien YouTube")
            } footer: {
                Text("YouTube ou YouTube Music › ta playlist › Partager › Copier le lien.")
            }

            Section {
                Button {
                    showFile = true
                } label: {
                    Label("Choisir le fichier exporté", systemImage: "doc.badge.arrow.up")
                }
                .disabled(busy)
            } header: {
                Text("Soundiiz")
            } footer: {
                Text("Sur soundiiz.com : ta playlist › Exporter › fichier (CSV, TXT ou JSON), puis enregistre-le dans Fichiers. Onde retrouve chaque titre dans le catalogue. Astuce : Soundiiz peut aussi transférer la playlist vers YouTube Music, il suffit ensuite d'en coller le lien ci-dessus.")
            }

            Section {
                TextEditor(text: $pasted)
                    .frame(minHeight: 110)
                    .font(.system(size: 15))
                    .scrollContentBackground(.hidden)
                    .overlay(alignment: .topLeading) {
                        if pasted.isEmpty {
                            Text("Un titre par ligne, ex. :\nLa donneuse - Lagui\nPROBATION - Gazo")
                                .font(.system(size: 15))
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8).padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }
                Button("Retrouver ces titres") { importEntries(TrackListParser.parse(pasted), name: "Ma liste") }
                    .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
            } header: {
                Text("Coller une liste")
            }

            Section {
                TextField("Lagui, Theodora, Gazo, Bouss", text: $artists)
                    .autocorrectionDisabled()
                Button("Créer la playlist", action: importArtists)
                    .disabled(artists.trimmingCharacters(in: .whitespaces).isEmpty || busy)
            } header: {
                Text("Playlist d'artistes")
            } footer: {
                Text("Leurs titres populaires entremêlés, plus quelques artistes proches.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle("Importer une playlist")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showFile, allowedContentTypes: [.commaSeparatedText, .plainText, .json, .text, .data], allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url),
                  let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                finish(false, "Impossible de lire ce fichier.")
                return
            }
            let entries = TrackListParser.parse(text)
            guard !entries.isEmpty else { finish(false, "Aucun titre reconnu dans ce fichier."); return }
            importEntries(entries, name: url.deletingPathExtension().lastPathComponent)
        }
    }

    private func start() {
        Router.shared.dismissKeyboard()
        busy = true
        message = nil
        progress = nil
    }

    private func finish(_ success: Bool, _ text: String) {
        ok = success
        message = text
        busy = false
        progress = nil
    }

    private func importLink() {
        guard let id = API.playlistId(from: link) else { finish(false, "Ce lien ne contient pas de playlist."); return }
        start()
        Task {
            do {
                let page = try await API.shared.fullPlaylist(id, auth: YTAccount.isConnected)
                guard !page.songs.isEmpty else { throw API.APIError.empty }
                if let existing = library.imported(id) {
                    library.replaceSongs(existing.id, with: page.songs)
                } else {
                    library.create(name: page.title.isEmpty ? "Playlist YouTube" : page.title, songs: page.songs, sourceId: id)
                }
                link = ""
                finish(true, "\(titres(page.songs.count)) ajoutés à la bibliothèque")
            } catch {
                finish(false, "Playlist introuvable : elle doit être publique ou non répertoriée (ou connecte ton compte).")
            }
        }
    }

    private func importEntries(_ entries: [TrackListParser.Entry], name: String) {
        guard !entries.isEmpty else { finish(false, "Aucun titre reconnu."); return }
        start()
        progress = (0, min(entries.count, 500))
        Task {
            let songs = await PlaylistBuilder.match(entries) { d, t in progress = (d, t) }
            guard !songs.isEmpty else { finish(false, "Aucun titre trouvé dans le catalogue."); return }
            library.create(name: name, songs: songs)
            pasted = ""
            finish(true, "« \(name) » : \(songs.count) titres retrouvés sur \(min(entries.count, 500))")
        }
    }

    private func importArtists() {
        let names = artists.split(whereSeparator: { $0 == "," || $0 == "\n" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !names.isEmpty else { return }
        start()
        Task {
            let songs = await PlaylistBuilder.fromArtists(names)
            guard !songs.isEmpty else { finish(false, "Artistes introuvables."); return }
            library.create(name: "Full " + names.joined(separator: " · "), songs: songs)
            artists = ""
            finish(true, "Playlist créée : \(titres(songs.count))")
        }
    }
}
