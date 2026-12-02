import Foundation

/// Transforme les réponses InnerTube (YouTube Music, client WEB_REMIX) en modèles Onde.
enum Parser {

    // MARK: - Utilitaires

    static func bigThumb(_ raw: String?, size: Int = 544) -> URL? {
        guard var s = raw, !s.isEmpty else { return nil }
        if s.hasPrefix("//") { s = "https:" + s }
        if s.contains("googleusercontent") || s.contains("ggpht") {
            if let r = s.range(of: #"=w\d+-h\d+[^&?]*$"#, options: .regularExpression) {
                s.replaceSubrange(r, with: "=w\(size)-h\(size)-l90-rj")
            } else if let r = s.range(of: #"=s\d+[^&?]*$"#, options: .regularExpression) {
                s.replaceSubrange(r, with: "=s\(size)")
            } else {
                // Variantes « =w60-c-h60-k-… » : on garde les options, on change seulement la taille.
                s = ImagePipeline.resized(s, size)
            }
        } else if let id = ImagePipeline.youTubeVideoId(s) {
            // Adresse canonique (toujours présente) ; la meilleure résolution est choisie au chargement.
            s = "https://i.ytimg.com/vi/\(id)/hqdefault.jpg"
        }
        return URL(string: s)
    }

    /// Badge « contenu explicite » (🅴) d'un élément de liste.
    static func isExplicit(_ r: J) -> Bool {
        for key in ["badges", "subtitleBadges"] {
            if r[key].array.contains(where: { $0.path("musicInlineBadgeRenderer.icon.iconType").string == "MUSIC_EXPLICIT_BADGE" }) { return true }
        }
        return false
    }

    static func thumb(_ j: J) -> URL? {
        let candidates = [
            j.path("musicThumbnailRenderer.thumbnail.thumbnails"),
            j.path("thumbnail.thumbnails"),
            j["thumbnails"],
            j.path("croppedSquareThumbnailRenderer.thumbnail.thumbnails"),
            j.path("thumbnail.musicThumbnailRenderer.thumbnail.thumbnails"),
        ]
        for c in candidates {
            let arr = c.array
            if let last = arr.last?["url"].string { return bigThumb(last) }
        }
        return nil
    }

    static func duration(_ s: String) -> Int? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard t.range(of: #"^\d{1,2}(:\d{2}){1,2}$"#, options: .regularExpression) != nil else { return nil }
        return t.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
    }

    static let typeLabels: Set<String> = [
        "Titre", "Titres", "Song", "Songs", "Vidéo", "Video", "Videos", "Vidéos", "Single", "Album", "EP",
        "Artiste", "Artist", "Playlist", "Épisode", "Episode", "Podcast", "Profil", "Profile",
    ]

    static func isNoise(_ t: String) -> Bool {
        let s = t.trimmingCharacters(in: .whitespaces)
        if s.isEmpty || s == "•" || s == "&" || s == "," || s == "·" { return true }
        let l = s.lowercased()
        return l.contains("vues") || l.contains("views") || l.contains("lectures") || l.contains("plays")
            || l.contains("abonnés") || l.contains("subscribers") || l.contains("titres") || l.contains("songs")
            || l.contains("minutes") || l.contains("heure")
    }

    static func kind(forBrowseId id: String?, pageType: String = "") -> ItemKind? {
        guard let id = id else { return nil }
        if id.hasPrefix("UC") || pageType.contains("ARTIST") { return .artist }
        if id.hasPrefix("MPRE") || pageType.contains("ALBUM") { return .album }
        if id.hasPrefix("VL") || id.hasPrefix("PL") || id.hasPrefix("RD") || id.hasPrefix("OLAK") || pageType.contains("PLAYLIST") { return .playlist }
        return nil
    }

    static func cleanPlaylistId(_ id: String) -> String {
        id.hasPrefix("VL") ? String(id.dropFirst(2)) : id
    }

    /// Lit des « runs » (sous-titres) : artistes liés, album lié, durée, textes restants.
    static func readRuns(_ runs: [J]) -> (artists: [ArtistRef], album: String?, albumId: String?, duration: Int, texts: [String]) {
        var artists: [ArtistRef] = []
        var album: String?
        var albumId: String?
        var dur = 0
        var texts: [String] = []
        for run in runs {
            let t = run["text"].string ?? ""
            let bid = run.path("navigationEndpoint.browseEndpoint.browseId").string
            let pt = run.path("navigationEndpoint.browseEndpoint.browseEndpointContextSupportedConfigs.browseEndpointContextMusicConfig.pageType").string ?? ""
            if let b = bid, kind(forBrowseId: b, pageType: pt) == .artist {
                artists.append(ArtistRef(name: t, id: b))
            } else if let b = bid, kind(forBrowseId: b, pageType: pt) == .album {
                album = t
                albumId = b
            } else if let d = Parser.duration(t) {
                dur = d
            } else if !isNoise(t) {
                texts.append(t.trimmingCharacters(in: .whitespaces))
            }
        }
        return (artists, album, albumId, dur, texts)
    }

    // MARK: - Éléments

    static func items(_ contents: [J]) -> [Item] {
        contents.compactMap { c -> Item? in
            if c["musicResponsiveListItemRenderer"].exists { return listItem(c["musicResponsiveListItemRenderer"]) }
            if c["musicTwoRowItemRenderer"].exists { return twoRow(c["musicTwoRowItemRenderer"]) }
            if c["playlistPanelVideoRenderer"].exists { return panel(c["playlistPanelVideoRenderer"]) }
            if c.path("playlistPanelVideoWrapperRenderer.primaryRenderer.playlistPanelVideoRenderer").exists {
                return panel(c.path("playlistPanelVideoWrapperRenderer.primaryRenderer.playlistPanelVideoRenderer"))
            }
            return nil
        }
    }

    static func listItem(_ r: J) -> Item? {
        let cols = r["flexColumns"].array.map { $0.path("musicResponsiveListItemFlexColumnRenderer.text") }
        guard let first = cols.first else { return nil }
        let title = first.text
        let titleRun = first["runs"][0]
        let playEp = r.path("overlay.musicItemThumbnailOverlayRenderer.content.musicPlayButtonRenderer.playNavigationEndpoint.watchEndpoint")
        let videoId = playEp["videoId"].string ?? r.path("playlistItemData.videoId").string ?? titleRun.path("navigationEndpoint.watchEndpoint.videoId").string
        let browseId = r.path("navigationEndpoint.browseEndpoint.browseId").string
        let pageType = r.path("navigationEndpoint.browseEndpoint.browseEndpointContextSupportedConfigs.browseEndpointContextMusicConfig.pageType").string ?? ""
        let mvType = playEp.path("watchEndpointMusicSupportedConfigs.watchEndpointMusicConfig.musicVideoType").string
            ?? titleRun.path("navigationEndpoint.watchEndpoint.watchEndpointMusicSupportedConfigs.watchEndpointMusicConfig.musicVideoType").string
        var runs: [J] = []
        for c in cols.dropFirst() { runs.append(contentsOf: c["runs"].array) }
        var info = readRuns(runs)
        if info.duration == 0, let d = Parser.duration(r.path("fixedColumns.0.musicResponsiveListItemFixedColumnRenderer.text").text) {
            info.duration = d
        }
        let th = Parser.thumb(r["thumbnail"])
        if let k = kind(forBrowseId: browseId, pageType: pageType), let bid = browseId {
            let sub = (info.artists.map(\.name) + info.texts).filter { !typeLabels.contains($0) }.joined(separator: " • ")
            return Item(id: k == .playlist ? cleanPlaylistId(bid) : bid, kind: k, title: title, subtitle: sub, thumb: th, song: nil)
        }
        guard let vid = videoId, !title.isEmpty else { return nil }
        var artists = info.artists
        if artists.isEmpty, let guess = info.texts.first(where: { !typeLabels.contains($0) }) {
            artists = [ArtistRef(name: guess, id: nil)]
        }
        let isVideo = mvType != nil && mvType != "MUSIC_VIDEO_TYPE_ATV"
        var song = Song(id: vid, title: title, artists: artists, album: info.album, albumId: info.albumId, duration: info.duration, thumb: th)
        if isExplicit(r) { song.explicit = true }
        return Item(id: vid, kind: isVideo ? .video : .song, title: title, subtitle: song.artistLine, thumb: th, song: song)
    }

    static func twoRow(_ r: J) -> Item? {
        let title = r["title"].text
        let ep = r["navigationEndpoint"]
        let bid = ep.path("browseEndpoint.browseId").string
        let pageType = ep.path("browseEndpoint.browseEndpointContextSupportedConfigs.browseEndpointContextMusicConfig.pageType").string ?? ""
        let vid = ep.path("watchEndpoint.videoId").string
        let info = readRuns(r.path("subtitle.runs").array)
        let sub = r["subtitle"].text
        let th = thumb(r["thumbnailRenderer"])
        if let k = kind(forBrowseId: bid, pageType: pageType), let b = bid {
            return Item(id: k == .playlist ? cleanPlaylistId(b) : b, kind: k, title: title, subtitle: sub, thumb: th, song: nil)
        }
        if let v = vid {
            var artists = info.artists
            if artists.isEmpty, let guess = info.texts.first(where: { !typeLabels.contains($0) }) {
                artists = [ArtistRef(name: guess, id: nil)]
            }
            var song = Song(id: v, title: title, artists: artists, album: info.album, albumId: info.albumId, duration: info.duration, thumb: th)
            if isExplicit(r) { song.explicit = true }
            return Item(id: v, kind: .song, title: title, subtitle: song.artistLine.isEmpty ? sub : song.artistLine, thumb: th, song: song)
        }
        if let pl = ep.path("watchPlaylistEndpoint.playlistId").string {
            return Item(id: cleanPlaylistId(pl), kind: .playlist, title: title, subtitle: sub, thumb: th, song: nil)
        }
        return nil
    }

    static func panel(_ r: J) -> Item? {
        guard let vid = r["videoId"].string else { return nil }
        let title = r["title"].text
        let info = readRuns(r.path("longBylineText.runs").array)
        var artists = info.artists
        if artists.isEmpty, let guess = info.texts.first { artists = [ArtistRef(name: guess, id: nil)] }
        let dur = Parser.duration(r["lengthText"].text) ?? 0
        let th = thumb(r)
        var song = Song(id: vid, title: title, artists: artists, album: info.album, albumId: info.albumId, duration: dur, thumb: th)
        if isExplicit(r) { song.explicit = true }
        return Item(id: vid, kind: .song, title: title, subtitle: song.artistLine, thumb: th, song: song)
    }

    // MARK: - Pages

    static func sectionList(_ root: J) -> [J] {
        let a = root.path("contents.singleColumnBrowseResultsRenderer.tabs.0.tabRenderer.content.sectionListRenderer.contents").array
        if !a.isEmpty { return a }
        return root.path("contents.twoColumnBrowseResultsRenderer.tabs.0.tabRenderer.content.sectionListRenderer.contents").array
    }

    static func shelves(_ sections: [J]) -> [Shelf] {
        var out: [Shelf] = []
        for s in sections {
            for key in ["musicCarouselShelfRenderer", "musicImmersiveCarouselShelfRenderer"] where s[key].exists {
                let sh = s[key]
                let title = sh.path("header.musicCarouselShelfBasicHeaderRenderer.title").text
                let its = items(sh["contents"].array)
                if !its.isEmpty { out.append(Shelf(title: title, items: its)) }
            }
            if s["musicShelfRenderer"].exists {
                let sh = s["musicShelfRenderer"]
                let its = items(sh["contents"].array)
                if !its.isEmpty { out.append(Shelf(title: sh["title"].text, items: its)) }
            }
        }
        return out
    }

    static func home(_ root: J) -> (shelves: [Shelf], continuation: String?) {
        let list = root.path("contents.singleColumnBrowseResultsRenderer.tabs.0.tabRenderer.content.sectionListRenderer")
        let cont = list.path("continuations.0.nextContinuationData.continuation").string
        return (shelves(list["contents"].array), cont)
    }

    static func homeContinuation(_ root: J) -> (shelves: [Shelf], continuation: String?) {
        let c = root.path("continuationContents.sectionListContinuation")
        return (shelves(c["contents"].array), c.path("continuations.0.nextContinuationData.continuation").string)
    }

    static func search(_ root: J) -> SearchResults {
        var res = SearchResults()
        let sections = root.path("contents.tabbedSearchResultsRenderer.tabs.0.tabRenderer.content.sectionListRenderer.contents").array
        func add(_ it: Item) {
            if !res.ordered.contains(where: { $0.id == it.id }) { res.ordered.append(it) }
            switch it.kind {
            case .song: if let s = it.song, !res.songs.contains(where: { $0.id == s.id }) { res.songs.append(s) }
            case .video: if let s = it.song { res.videos.append(s) }
            case .album: res.albums.append(it)
            case .artist: res.artists.append(it)
            case .playlist: res.playlists.append(it)
            }
        }
        for s in sections {
            let card = s["musicCardShelfRenderer"]
            if card.exists {
                let titleRun = card.path("title.runs.0")
                let ep = titleRun["navigationEndpoint"]
                let bid = ep.path("browseEndpoint.browseId").string
                let pt = ep.path("browseEndpoint.browseEndpointContextSupportedConfigs.browseEndpointContextMusicConfig.pageType").string ?? ""
                let vid = ep.path("watchEndpoint.videoId").string ?? card.path("onTap.watchEndpoint.videoId").string
                let sub = card["subtitle"].text
                let th = thumb(card["thumbnail"])
                if let k = kind(forBrowseId: bid, pageType: pt), let b = bid {
                    res.top = Item(id: k == .playlist ? cleanPlaylistId(b) : b, kind: k, title: card["title"].text, subtitle: sub, thumb: th, song: nil)
                } else if let v = vid {
                    let info = readRuns(card.path("subtitle.runs").array)
                    var artists = info.artists
                    if artists.isEmpty, let g = info.texts.first(where: { !typeLabels.contains($0) }) { artists = [ArtistRef(name: g, id: nil)] }
                    var song = Song(id: v, title: card["title"].text, artists: artists, album: info.album, albumId: info.albumId, duration: info.duration, thumb: th)
                    if isExplicit(card) { song.explicit = true }
                    res.top = Item(id: v, kind: .song, title: song.title, subtitle: sub, thumb: th, song: song)
                }
                // Les titres d'une carte d'artiste n'ont pas de nom d'artiste : on le reprend de la carte.
                let cardArtist: ArtistRef? = res.top.flatMap { $0.kind == .artist ? ArtistRef(name: $0.title, id: $0.id) : nil }
                items(card["contents"].array).map { it -> Item in
                    guard let a = cardArtist, var s = it.song, s.artists.isEmpty else { return it }
                    s.artists = [a]
                    var it = it
                    it.song = s
                    it.subtitle = a.name
                    return it
                }.forEach(add)
                continue
            }
            let shelf = s["musicShelfRenderer"]
            if shelf.exists { items(shelf["contents"].array).forEach(add) }
            // Nouveau format (2026) : un résultat par bloc, déjà classés par pertinence.
            let sec = s["itemSectionRenderer"]
            if sec.exists { items(sec["contents"].array).forEach(add) }
        }
        if res.top == nil {
            if let a = res.artists.first { res.top = a } else if let s = res.songs.first { res.top = Item(id: s.id, kind: .song, title: s.title, subtitle: s.artistLine, thumb: s.thumb, song: s) }
        }
        return res
    }

    static func suggestions(_ root: J) -> [String] {
        var out: [String] = []
        for sec in root["contents"].array {
            for c in sec.path("searchSuggestionsSectionRenderer.contents").array {
                let t = c.path("searchSuggestionRenderer.suggestion").text
                if !t.isEmpty { out.append(t) }
            }
        }
        return Array(out.prefix(8))
    }

    /// Résultats directs proposés pendant la frappe (artistes, titres, albums).
    static func suggestionItems(_ root: J) -> [Item] {
        var out: [Item] = []
        for sec in root["contents"].array {
            out += items(sec.path("searchSuggestionsSectionRenderer.contents").array)
        }
        return out.filter { $0.kind != .video }
    }

    static func artist(_ root: J, id: String) -> ArtistPage {
        var h = root.path("header.musicImmersiveHeaderRenderer")
        if !h.exists { h = root.path("header.musicVisualHeaderRenderer") }
        if !h.exists { h = root.path("contents.twoColumnBrowseResultsRenderer.tabs.0.tabRenderer.content.sectionListRenderer.contents.0.musicResponsiveHeaderRenderer") }
        let name = h["title"].text
        var page = ArtistPage(
            id: id,
            name: name,
            thumb: thumb(h["thumbnail"]) ?? thumb(h["foregroundThumbnail"]),
            subscribers: h.path("subscriptionButton.subscribeButtonRenderer.subscriberCountText").text,
            description: h["description"].text,
            songs: [],
            songsBrowseId: nil,
            shelves: []
        )
        for key in ["startRadioButton", "playButton"] {
            let ep = h.path("\(key).buttonRenderer.navigationEndpoint")
            let pid = ep.path("watchEndpoint.playlistId").string ?? ep.path("watchPlaylistEndpoint.playlistId").string
            if key == "startRadioButton" { page.radioId = pid } else { page.shuffleId = pid }
        }
        if page.subscribers.isEmpty { page.subscribers = h["monthlyListenerCount"].text }
        // « 6,54 M » seul : on précise qu'il s'agit d'abonnés.
        if page.subscribers.range(of: #"^[\d\s,\.\u00a0\u202f]+[kKM]?\s*$"#, options: .regularExpression) != nil {
            page.subscribers += page.subscribers.hasSuffix("M") ? " d'abonnés" : " abonnés"
        }
        for s in sectionList(root) {
            if s["musicShelfRenderer"].exists {
                let sh = s["musicShelfRenderer"]
                page.songs = items(sh["contents"].array).compactMap { it -> Song? in
                    guard var song = it.song else { return nil }
                    if song.artists.isEmpty { song.artists = [ArtistRef(name: name, id: id)] }
                    return song
                }
                page.songsBrowseId = sh.path("title.runs.0.navigationEndpoint.browseEndpoint.browseId").string
                    ?? sh.path("bottomEndpoint.browseEndpoint.browseId").string
            } else if s["musicDescriptionShelfRenderer"].exists, page.description.isEmpty {
                page.description = s.path("musicDescriptionShelfRenderer.description").text
            } else {
                page.shelves.append(contentsOf: shelves([s]))
            }
        }
        return page
    }

    static func collection(_ root: J, id: String, isAlbum: Bool) -> CollectionPage {
        var title = ""
        var subtitle = ""
        var artists: [ArtistRef] = []
        var th: URL?
        var tracks: [J] = []
        let two = root.path("contents.twoColumnBrowseResultsRenderer")
        if two.exists {
            let first = two.path("tabs.0.tabRenderer.content.sectionListRenderer.contents.0")
            let h = first["musicResponsiveHeaderRenderer"].exists ? first["musicResponsiveHeaderRenderer"] : first.path("musicEditablePlaylistDetailHeaderRenderer.header.musicResponsiveHeaderRenderer")
            title = h["title"].text
            subtitle = h["subtitle"].text
            let strap = readRuns(h.path("straplineTextOne.runs").array)
            artists = strap.artists
            if artists.isEmpty, !h["straplineTextOne"].text.isEmpty { artists = [ArtistRef(name: h["straplineTextOne"].text, id: nil)] }
            th = thumb(h["thumbnail"])
            let sec = two.path("secondaryContents.sectionListRenderer.contents.0")
            tracks = sec.path("musicShelfRenderer.contents").array
            if tracks.isEmpty { tracks = sec.path("musicPlaylistShelfRenderer.contents").array }
        } else {
            let h = root.path("header.musicDetailHeaderRenderer")
            title = h["title"].text
            let info = readRuns(h.path("subtitle.runs").array)
            artists = info.artists
            subtitle = h["subtitle"].text
            th = thumb(h["thumbnail"])
            let sec = sectionList(root).first ?? J(nil)
            tracks = sec.path("musicShelfRenderer.contents").array
            if tracks.isEmpty { tracks = sec.path("musicPlaylistShelfRenderer.contents").array }
        }
        let songs: [Song] = items(tracks).compactMap { it -> Song? in
            guard var s = it.song else { return nil }
            if isAlbum {
                if s.artists.isEmpty { s.artists = artists }
                s.album = title
                s.albumId = id
                if s.thumb == nil { s.thumb = th }
            }
            return s
        }
        return CollectionPage(id: id, title: title, subtitle: subtitle, artists: artists, thumb: th, songs: songs, isAlbum: isAlbum)
    }

    /// Jeton de la page suivante d'une liste de titres (deux formats InnerTube possibles).
    static func playlistContinuation(_ root: J) -> String? {
        let two = root.path("contents.twoColumnBrowseResultsRenderer.secondaryContents.sectionListRenderer.contents.0")
        let shelf = two["musicPlaylistShelfRenderer"].exists ? two["musicPlaylistShelfRenderer"] : two["musicShelfRenderer"]
        if let t = continuationToken(in: shelf) { return t }
        let one = sectionList(root).first ?? J(nil)
        return continuationToken(in: one["musicPlaylistShelfRenderer"])
    }

    static func continuationToken(in shelf: J) -> String? {
        if let t = shelf["contents"].array.last?.path("continuationItemRenderer.continuationEndpoint.continuationCommand.token").string { return t }
        return shelf.path("continuations.0.nextContinuationData.continuation").string
    }

    /// Page suivante : titres + jeton de la page d'après.
    static func playlistPage(_ root: J) -> (songs: [Song], next: String?) {
        let items = root.path("onResponseReceivedActions.0.appendContinuationItemsAction.continuationItems").array
        if !items.isEmpty {
            let next = items.last?.path("continuationItemRenderer.continuationEndpoint.continuationCommand.token").string
            return (Parser.items(items).compactMap(\.song), next)
        }
        let c = root.path("continuationContents.musicPlaylistShelfContinuation")
        return (Parser.items(c["contents"].array).compactMap(\.song), c.path("continuations.0.nextContinuationData.continuation").string)
    }

    static func radio(_ root: J) -> [Song] {
        let c = root.path("contents.singleColumnMusicWatchNextResultsRenderer.tabbedRenderer.watchNextTabbedResultsRenderer.tabs.0.tabRenderer.content.musicQueueRenderer.content.playlistPanelRenderer.contents").array
        return items(c).compactMap(\.song)
    }
}
