import Foundation
import AVFoundation
import MediaPlayer
import SwiftUI
import Combine
import UIKit

/// Position / durée, publiées plusieurs fois par seconde. Séparées du lecteur pour que seules
/// les vues qui en ont besoin (barre de progression, paroles) se redessinent.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var position: Double = 0
    @Published var duration: Double = 0
    var progress: Double { duration > 0 ? min(1, max(0, position / duration)) : 0 }
}

/// État minimal du titre en cours, pour les lignes de listes : elles ne se redessinent
/// que quand le titre en cours, la lecture/pause ou la couleur changent vraiment.
@MainActor
final class NowPlayingState: ObservableObject {
    @Published private(set) var currentId: String?
    @Published private(set) var isPlaying = false
    @Published private(set) var accent: Color = Theme.brand
    @Published private(set) var hasCurrent = false

    func sync(id: String?, playing: Bool, accent a: Color) {
        if currentId != id { currentId = id }
        if isPlaying != playing { isPlaying = playing }
        if accent != a { accent = a }
        if hasCurrent != (id != nil) { hasCurrent = id != nil }
    }
}

@MainActor
final class Player: ObservableObject {
    static let shared = Player()
    let clock = PlaybackClock()
    let now = NowPlayingState()

    @Published private(set) var queue: [Song] = [] { didSet { syncNow() } }
    @Published private(set) var index: Int = -1 { didSet { syncNow() } }
    /// Intention de lecture (optimiste : vrai dès l'appui, avant que le son arrive).
    @Published private(set) var isPlaying = false { didSet { syncNow() } }
    @Published private(set) var isBuffering = false
    @Published private(set) var palette: Palette = .fallback { didSet { syncNow() } }

    #if DEBUG
    /// Titre réellement joué par AVFoundation (tests).
    var debugAudioId: String? { player.currentItem.flatMap { itemSong[ObjectIdentifier($0)] } }
    var debugVolume: Float { player.volume }
    var debugTail: String {
        let r = String(format: " · vitesse ×%.3f", player.rate)
        let e = (debugMixError.map { String(format: " · écart de temps %+.0f ms", $0 * 1000) } ?? "")
            + String(format: " · brut A %.3f B %.3f", tail?.currentTime().seconds ?? -1, player.currentTime().seconds)
        return (tail.map { String(format: "fin %.2f à %.1f s", $0.volume, $0.currentTime().seconds) } ?? "pas de mélange") + r + (tail != nil ? e : "")
    }
    #endif

    private func syncNow() { now.sync(id: current?.id, playing: isPlaying, accent: palette.accent) }

    /// N'écrit (et ne publie) que si la valeur change : évite de redessiner l'interface pour rien.
    private func setBuffering(_ b: Bool) { if isBuffering != b { isBuffering = b } }
    private func setPlaying(_ p: Bool) { if isPlaying != p { isPlaying = p } }
    private func setError(_ e: String?) { if errorMessage != e { errorMessage = e } }
    /// « Lecture auto ∞ » : des titres similaires suivent quand la file se termine.
    @Published var autoplay = UserDefaults.standard.object(forKey: "autoplay") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoplay, forKey: "autoplay") }
    }
    /// Minuteur de sommeil : arrêt à une heure donnée, ou à la fin du titre en cours.
    @Published private(set) var sleepAt: Date?
    @Published private(set) var sleepEndOfTrack = false
    @Published var shuffle = false
    @Published var repeatMode: RepeatMode = .off { didSet { applyRepeatMode() } }
    @Published var errorMessage: String?

    enum RepeatMode: String, Codable { case off, all, one }

    var accent: Color { palette.accent }
    var current: Song? { queue.indices.contains(index) ? queue[index] : nil }
    var upNext: [Song] { index + 1 < queue.count ? Array(queue[(index + 1)...]) : [] }

    private let player = AVQueuePlayer()
    private var timeObserver: Any?
    private var bag = Set<AnyCancellable>()
    private var itemObservers: [ObjectIdentifier: AnyCancellable] = [:]
    private var itemSong: [ObjectIdentifier: String] = [:]
    private var itemLoudness: [ObjectIdentifier: Double] = [:]
    /// Durée réelle annoncée par le serveur (garde-fou si AVPlayer se trompe de durée).
    private var itemExpected: [ObjectIdentifier: Double] = [:]
    /// Titres dont le flux direct est mal lu (durée tronquée, démarrage trop lent) : lus en HLS.
    private var hlsOnly = Set<String>()
    private var forcedEnd = false
    /// Volume du titre (après égalisation éventuelle), sur lequel s'appliquent les fondus AutoMix.
    private var baseVolume: Float = 1
    private var fadeInPending = false
    /// Durée de la montée du titre suivant (2,5 s, ou toute la durée du fondu pendant un vrai mélange).
    private var fadeInSeconds: Double = 2.5
    // Vrai fondu enchaîné (AutoMix) : un second lecteur joue la fin du titre pendant que le
    // lecteur principal a déjà commencé le suivant. Les deux sons se superposent.
    private var tail: AVPlayer?
    private var tailFor: ObjectIdentifier?
    private var tailStart: Double = 0
    private var tailBoundary: Any?
    private var tailFadeStartedAt: Date?
    // Calage des temps (beat matching) : plan calculé à l'avance, boucle de correction pendant le mélange.
    private var mixPlanFor: ObjectIdentifier?
    private var mixPlan: BeatSync.Plan?
    private var mixAnalysis: Task<Void, Never>?
    private var lockTimer: Timer?
    private var rateRampFrom: (rate: Double, at: Date)?
    private var lockErr: Double?
    private var lockStartErr: Double?
    private var lockLastB: Double?
    private var lockPlanRate: Double?
    private var lockRateSetAt = Date.distantPast
    /// Retard moyen du démarrage du titre suivant (appris d'un mélange à l'autre), compensé d'avance.
    private var startLag: Double = UserDefaults.standard.object(forKey: "automixStartLag") as? Double ?? 0.25
    #if DEBUG
    var debugMixError: Double?
    #endif
    private var loadTask: Task<Void, Never>?
    private var nextTask: Task<Void, Never>?
    private var usedHLS = false
    private var seeking = false
    private var radioLoading = false
    private var replacing = false
    /// Le préchargement des titres suivants attend que le titre courant ait démarré (priorité au son).
    private var upcomingPending = false

    // Mesures
    private var tapAt: Date?
    private var tapSong: String?
    private var tapCached = false
    private var endedAt: Date?

    private init() {
        configureSession()
        configureRemote()
        player.automaticallyWaitsToMinimizeStalling = true
        player.actionAtItemEnd = .advance
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.2, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, !self.seeking else { return }
                let s = t.seconds
                self.clock.position = s.isFinite ? s : 0
                self.checkRealEnd(s)
                self.applyFades(s)
                self.checkSleep()
            }
        }
        player.publisher(for: \.timeControlStatus)
            .receive(on: RunLoop.main)
            .sink { [weak self] st in self?.statusChanged(st) }
            .store(in: &bag)
        player.publisher(for: \.currentItem)
            .receive(on: RunLoop.main)
            .sink { [weak self] item in self?.currentItemChanged(item) }
            .store(in: &bag)
        #if DEBUG
        NotificationCenter.default.publisher(for: .AVPlayerItemNewErrorLogEntry)
            .receive(on: RunLoop.main)
            .sink { n in
                guard let it = n.object as? AVPlayerItem, let e = it.errorLog()?.events.last else { return }
                Metrics.trace("· erreur AVFoundation \(e.errorStatusCode) \(e.errorDomain) \(e.errorComment ?? "")")
            }
            .store(in: &bag)
        #endif
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)
            .receive(on: RunLoop.main)
            .sink { [weak self] n in self?.itemEnded(n.object as? AVPlayerItem) }
            .store(in: &bag)
        restoreSession()
    }

    /// Position exacte (paroles mot à mot).
    var preciseTime: Double {
        let s = player.currentTime().seconds
        return s.isFinite ? s : 0
    }

    // MARK: - AutoMix (fondu enchaîné)

    static let automixKey = "automix"
    static let automixSecondsKey = "automixSeconds"
    private var automixOn: Bool { UserDefaults.standard.object(forKey: Self.automixKey) as? Bool ?? true }
    private var automixSeconds: Double {
        let v = UserDefaults.standard.double(forKey: Self.automixSecondsKey)
        return v > 0 ? v : 6
    }

    /// AutoMix : les dernières secondes du titre se superposent au début du suivant.
    /// Si le mélange n'est pas prêt à temps, repli sur l'ancien fondu (baisse puis remontée).
    private func applyFades(_ pos: Double) {
        updateTailVolume()
        guard let cur = player.currentItem else { return }
        var k: Float = 1
        if automixOn {
            let d = itemExpected[ObjectIdentifier(cur)] ?? clock.duration
            let f = automixSeconds
            if canMix(d: d) {
                let rem = d - pos
                // ~30 s avant : analyse des temps (fin de ce titre, début du suivant).
                if rem < f + 30, rem > f + 2, mixPlanFor != ObjectIdentifier(cur) { analyzeMix(cur, mixAt: d - f) }
                // Préparation quelques secondes avant : la fin du titre est chargée dans le second lecteur.
                if rem < f + 6, rem > f + 0.5, tailFor != ObjectIdentifier(cur) { prepareTail(cur, start: d - f) }
                // Pas de mélange prêt : on baisse simplement le son (ancien comportement).
                if rem < f, tailFor != ObjectIdentifier(cur) { k = Float(max(0.04, rem / f)) }
            }
            if fadeInPending {
                let fi = fadeInSeconds
                if pos < fi { k = min(k, Float(max(0.08, pos / fi))) } else { fadeInPending = false; fadeInSeconds = 2.5 }
            }
        } else {
            fadeInPending = false
        }
        let v = baseVolume * k
        if abs(player.volume - v) > 0.004 { player.volume = v }
    }

    private func canMix(d: Double) -> Bool {
        let f = automixSeconds
        return isPlaying && d > f * 3 && repeatMode != .one && !sleepEndOfTrack && (nextIndex() != nil || autoplay)
    }

    /// Charge la fin du titre en cours dans le second lecteur, prête à démarrer pile au bon moment.
    private func prepareTail(_ cur: AVPlayerItem, start: Double) {
        stopTail()
        let id = ObjectIdentifier(cur)
        tailFor = id
        tailStart = start
        let item = AVPlayerItem(asset: cur.asset)
        item.preferredForwardBufferDuration = 10
        let t = AVPlayer(playerItem: item)
        t.automaticallyWaitsToMinimizeStalling = false
        t.volume = 0
        tail = t
        t.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
        // Démarrage exact quand le lecteur principal atteint ce point.
        tailBoundary = player.addBoundaryTimeObserver(forTimes: [NSValue(time: CMTime(seconds: start, preferredTimescale: 600))], queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.startMix(for: id) }
        }
        Metrics.log("AutoMix : fin du titre préparée (à \(Int(start)) s)")
    }

    /// Le second lecteur prend la fin du titre ; le principal passe tout de suite au suivant, qui monte.
    private func startMix(for id: ObjectIdentifier) {
        guard let t = tail, tailFor == id, let cur = player.currentItem, ObjectIdentifier(cur) == id,
              isPlaying, automixOn else { return }
        guard t.currentItem?.status == .readyToPlay else {
            Metrics.log("AutoMix : fin pas encore chargée, simple fondu")
            stopTail(keepMarker: true)
            return
        }
        if let b = tailBoundary { player.removeTimeObserver(b); tailBoundary = nil }
        t.volume = player.volume
        t.play()
        tailFadeStartedAt = Date()
        fadeInSeconds = automixSeconds
        Metrics.log("AutoMix : mélange de \(Int(automixSeconds)) s vers le titre suivant")
        if player.items().count > 1 {
            let nextItem = player.items()[1]
            let plan = (mixPlanFor == id) ? mixPlan : nil
            if let plan {
                // Le suivant démarre sur un temps, à la vitesse du titre qui se termine.
                nextItem.seek(to: CMTime(seconds: plan.startB + startLag * plan.rate, preferredTimescale: 44100), toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
            }
            player.advanceToNextItem()
            fadeInPending = true
            if let plan {
                player.rate = Float(plan.rate)
                startBeatLock(plan)
                Metrics.log("AutoMix calé sur les temps : \(plan)")
            }
        } else {
            next(auto: true)
            fadeInPending = true
            fadeInSeconds = automixSeconds
        }
        player.volume = baseVolume * 0.08
    }

    /// La fin du titre précédent s'efface sur toute la durée du fondu, puis le second lecteur s'arrête.
    private func updateTailVolume() {
        updateRateRamp()
        guard let t = tail, let started = tailFadeStartedAt else { return }
        let el = Date().timeIntervalSince(started)
        let f = automixSeconds
        if el >= f + 0.3 || t.currentItem?.status == .failed {
            stopTail()
            return
        }
        let k = Float(max(0, 1 - el / f))
        t.volume = baseVolume * k * k   // descente un peu plus rapide au début : la voix suivante ressort
    }

    // MARK: - Calage des temps

    /// Analyse en arrière-plan : tempo et temps de la fin de ce titre et du début du suivant.
    private func analyzeMix(_ cur: AVPlayerItem, mixAt: Double) {
        let id = ObjectIdentifier(cur)
        mixPlanFor = id
        mixPlan = nil
        mixAnalysis?.cancel()
        guard !usedHLS, let a = itemSong[id], let ni = nextIndex() else { return }
        let b = queue[ni].id
        mixAnalysis = Task { [weak self] in
            async let srcA = Self.beatSource(a)
            async let srcB = Self.beatSource(b)
            guard let sa = await srcA, let sb = await srcB else { return }
            let t = Date()
            async let ba = BeatSync.analyze(sa, from: mixAt - 18, to: mixAt)
            async let bb = BeatSync.analyze(sb, from: 0, to: 18)
            let (beatsA, beatsB) = await (ba, bb)
            guard let self, !Task.isCancelled, self.mixPlanFor == id else { return }
            let ms = Int(Date().timeIntervalSince(t) * 1000)
            guard let beatsA, let beatsB else {
                Metrics.log("AutoMix : temps pas assez nets (\(beatsA?.description ?? "fin ?") / \(beatsB?.description ?? "début ?")) — simple fondu, \(ms) ms")
                return
            }
            self.mixPlan = BeatSync.plan(a: beatsA, b: beatsB, mixAt: mixAt)
            Metrics.log("AutoMix : fin \(beatsA), début du suivant \(beatsB) → \(self.mixPlan.map { "calage \($0)" } ?? "tempos trop éloignés, simple fondu") — \(ms) ms")
        }
    }

    private nonisolated static func beatSource(_ id: String) async -> BeatSync.Source? {
        if let f = Downloads.localFile(id) { return .local(f) }
        if let s = await API.shared.cachedStream(id), let u = s.url { return .remote(u) }
        return nil
    }

    /// Boucle de correction (20 fois par seconde) : la position du suivant suit la grille du titre qui se termine.
    private func startBeatLock(_ plan: BeatSync.Plan) {
        lockTimer?.invalidate()
        lockErr = nil
        lockStartErr = nil
        lockLastB = nil
        lockPlanRate = plan.rate
        lockRateSetAt = Date()
        lockTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.beatLockTick(plan) }
        }
    }

    private func beatLockTick(_ plan: BeatSync.Plan) {
        // Fin du mélange (ou fin du titre précédent) : plus rien à caler.
        let nearEnd = tailFadeStartedAt.map { Date().timeIntervalSince($0) > automixSeconds - 0.6 } ?? true
        guard isPlaying, let t = tail, !nearEnd else {
            // Mélange terminé : retour en douceur à la vitesse normale (4 s).
            endBeatLock()
            if isPlaying, abs(Double(player.rate) - 1) > 0.001 { rateRampFrom = (Double(player.rate), Date()) }
            return
        }
        let ta = t.currentTime().seconds, tb = player.currentTime().seconds
        guard ta.isFinite, tb.isFinite else { return }
        let err = tb - (plan.refB + plan.rate * (ta - plan.refA))   // > 0 : le suivant est en avance
        // On attend que le suivant ait vraiment démarré (le lecteur met un instant à passer au titre).
        if lockStartErr == nil {
            if let last = lockLastB, tb > last + 0.004 { lockStartErr = err } else { lockLastB = tb; return }
        }
        lockErr = lockErr.map { $0 * 0.7 + err * 0.3 } ?? err
        let e = lockErr ?? err
        #if DEBUG
        debugMixError = e
        #endif
        // Changer de vitesse fait « sauter » un peu l'algorithme : rarement, et seulement si ça vaut le coup.
        // Correction franche tant que le suivant est discret (inaudible), douce ensuite.
        let quiet = player.volume < baseVolume * 0.4
        let limit = quiet ? 0.12 : 0.04
        // Chaque changement de vitesse coûte un peu de calage : on ne corrige qu'un écart audible (> 40 ms).
        let k = abs(e) < 0.04 ? 0 : max(-limit, min(limit, e * (quiet ? 1.6 : 1.0)))
        let want = plan.rate * (1 - k)
        if abs(want - Double(player.rate)) > 0.01, Date().timeIntervalSince(lockRateSetAt) > 1.0 {
            player.rate = Float(want)
            lockRateSetAt = Date()
        }
    }

    /// Fin du calage : on retient le retard constaté au départ pour le compenser la prochaine fois.
    private func endBeatLock() {
        lockTimer?.invalidate(); lockTimer = nil
        guard let e0 = lockStartErr, let r = lockPlanRate, abs(e0) < 0.6 else { return }
        lockStartErr = nil
        // Écart négatif = le suivant a démarré en retard → on le lance un peu plus loin.
        startLag = max(0, min(0.5, startLag - e0 / r * 0.7))
        UserDefaults.standard.set(startLag, forKey: "automixStartLag")
        Metrics.log(String(format: "AutoMix : écart au départ %+.0f ms → compensation %.0f ms", e0 * 1000, startLag * 1000))
    }

    /// Appelé par l'horloge du lecteur : fin de la remise à vitesse normale.
    private func updateRateRamp() {
        guard let r = rateRampFrom else { return }
        guard isPlaying else { rateRampFrom = nil; return }
        // Quatre paliers d'une seconde (chaque changement de vitesse coûte un peu : pas de changement continu).
        let step = min(4, floor(Date().timeIntervalSince(r.at)) + 1)
        let want = r.rate + (1 - r.rate) * step / 4
        if abs(Double(player.rate) - want) > 0.002 { player.rate = Float(want) }
        if step >= 4 { rateRampFrom = nil }
    }

    /// Arrête le mélange (pause, saut de titre, recherche dans le titre…).
    private func stopTail(keepMarker: Bool = false) {
        if let b = tailBoundary { player.removeTimeObserver(b); tailBoundary = nil }
        tail?.pause()
        tail?.replaceCurrentItem(with: nil)
        tail = nil
        tailFadeStartedAt = nil
        if !keepMarker { tailFor = nil }
        if lockTimer != nil {
            endBeatLock()
            if isPlaying, abs(Double(player.rate) - 1) > 0.001 { rateRampFrom = (Double(player.rate), Date()) }
        }
    }

    // MARK: - Minuteur de sommeil

    func setSleepTimer(minutes: Int?) {
        sleepEndOfTrack = false
        sleepAt = minutes.map { Date().addingTimeInterval(Double($0) * 60) }
    }

    func setSleepAtEndOfTrack() {
        sleepAt = nil
        sleepEndOfTrack = true
    }

    private func checkSleep() {
        guard let at = sleepAt, Date() >= at else { return }
        sleepAt = nil
        Metrics.log("minuteur de sommeil : pause")
        pause()
    }

    /// Garde-fou : la vraie fin du titre est dépassée (durée mal lue) → titre suivant.
    private func checkRealEnd(_ pos: Double) {
        guard !forcedEnd, isPlaying, let cur = player.currentItem,
              let d = itemExpected[ObjectIdentifier(cur)], pos > d + 1.5 else { return }
        forcedEnd = true
        Metrics.log("fin réelle dépassée (\(Int(pos)) s / \(Int(d)) s) : titre suivant")
        endedAt = Date()
        if repeatMode == .one { seek(to: 0); forcedEnd = false; return }
        if player.items().count > 1 { player.advanceToNextItem() } else { next(auto: true) }
    }

    // MARK: - Session audio / écran de verrouillage

    private func configureSession() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, policy: .longFormAudio)
        try? s.setActive(true)
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] n in
                guard let self, let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                if type == .began {
                    Metrics.log("interruption audio (début)")
                    self.setPlaying(false)
                    self.updateNowPlaying()
                    return
                }
                guard let optRaw = n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt,
                      AVAudioSession.InterruptionOptions(rawValue: optRaw).contains(.shouldResume) else { return }
                self.play()
            }
            .store(in: &bag)
    }

    private func configureRemote() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.play(); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.toggle(); return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in self?.previous(); return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            if let e = e as? MPChangePlaybackPositionCommandEvent { self?.seek(to: e.positionTime) }
            return .success
        }
    }

    private var nowPlayingArtLoading: URL?

    private func updateNowPlaying() {
        guard let s = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: s.title,
            MPMediaItemPropertyArtist: s.artistLine,
            MPMediaItemPropertyPlaybackDuration: clock.duration > 0 ? clock.duration : Double(s.duration),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying && !isBuffering ? 1.0 : 0.0,
        ]
        if let a = s.album { info[MPMediaItemPropertyAlbumTitle] = a }
        if s.isLive {
            // Direct : pas de durée ni de barre de progression sur l'écran verrouillé.
            info[MPNowPlayingInfoPropertyIsLiveStream] = true
            info[MPMediaItemPropertyPlaybackDuration] = nil
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = nil
        }
        if let url = s.thumb, let img = ImagePipeline.shared.cached(url, px: 1080) ?? ImagePipeline.shared.anyCached(url) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        // Fond d'écran verrouillé plein écran (pochette animée 3:4, iOS 26+), seulement en haute définition.
        if #available(iOS 26.0, *), LockArtwork.supported,
           let url = s.thumb, let big = ImagePipeline.shared.cached(url, px: 1080), big.size.width >= 600 {
            info[MPNowPlayingInfoProperty3x4AnimatedArtwork] = LockArtwork.shared.artwork(songId: s.id, image: big)
        }
        // Écran verrouillé / Centre de contrôle : jamais la petite version de la liste.
        if let url = s.thumb, ImagePipeline.shared.cached(url, px: 1080) == nil, nowPlayingArtLoading != url {
            nowPlayingArtLoading = url
            let id = s.id
            Task { [weak self] in
                _ = await ImagePipeline.shared.image(url, px: 1080)
                guard let self, self.current?.id == id else { return }
                self.updateNowPlaying()
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // MARK: - File d'attente

    func play(_ songs: [Song], at start: Int = 0, shuffled: Bool = false) {
        guard !songs.isEmpty else { return }
        var list = songs
        var i = max(0, min(start, songs.count - 1))
        if shuffled {
            let first = songs[i]
            list = [first] + songs.enumerated().filter { $0.offset != i }.map(\.element).shuffled()
            i = 0
        }
        shuffle = shuffled
        queue = list
        load(i)
    }

    func playNext(_ song: Song) {
        if index < 0 { play([song]); return }
        queue.insert(song, at: index + 1)
        queueChanged()
    }

    /// Plusieurs titres juste après celui en cours (album ou playlist).
    func playNext(_ songs: [Song]) {
        guard !songs.isEmpty else { return }
        if index < 0 { play(songs); return }
        queue.insert(contentsOf: songs, at: index + 1)
        queueChanged()
    }

    /// Plusieurs titres à la fin de la file.
    func playLast(_ songs: [Song]) {
        guard !songs.isEmpty else { return }
        if index < 0 { play(songs); return }
        queue.append(contentsOf: songs)
        queueChanged()
    }

    func addToQueue(_ song: Song) {
        if index < 0 { play([song]); return }
        queue.append(song)
        queueChanged()
    }

    /// Complète la file sans retour haptique (chargement en arrière-plan).
    func appendQuietly(_ songs: [Song]) {
        guard index >= 0, !songs.isEmpty else { return }
        queue.append(contentsOf: songs)
        queueChanged()
    }

    func jump(to i: Int) { load(i) }

    func remove(at i: Int) {
        guard queue.indices.contains(i), i != index else { return }
        queue.remove(at: i)
        if i < index { index -= 1 }
        queueChanged()
    }

    /// Réorganise « À suivre » (indices relatifs à upNext).
    func moveUpNext(from source: IndexSet, to destination: Int) {
        let base = index + 1
        queue.move(fromOffsets: IndexSet(source.map { $0 + base }), toOffset: destination + base)
        queueChanged()
    }

    func removeUpNext(at offsets: IndexSet) {
        let base = index + 1
        for o in offsets.sorted(by: >) where queue.indices.contains(o + base) { queue.remove(at: o + base) }
        queueChanged()
    }

    func toggleShuffle() {
        shuffle.toggle()
        guard index >= 0, shuffle, index + 1 < queue.count else { return }
        let rest = Array(queue[(index + 1)...]).shuffled()
        queue = Array(queue[...index]) + rest
        queueChanged()
    }

    func cycleRepeat() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    /// Radio d'un titre : le son part tout de suite, la suite arrive en arrière-plan.
    func startRadio(from song: Song) {
        play([song])
        Task {
            guard let list = try? await API.shared.radio(song.id), current?.id == song.id else { return }
            let known = Set(queue.map(\.id))
            queue.append(contentsOf: list.filter { !known.contains($0.id) }.prefix(40))
            queueChanged()
        }
    }

    /// Mix (radio d'artiste RDEM…, ou tout autre playlist de lecture).
    func playMix(playlistId: String, fallback: [Song] = [], shuffled: Bool = false) {
        if let first = fallback.first, !shuffled {
            // Démarrage instantané sur un titre connu, puis on complète avec le mix.
            play([first])
            Task {
                let list = (try? await API.shared.watchList(playlistId: playlistId)) ?? fallback
                guard current?.id == first.id else { return }
                let known = Set(queue.map(\.id))
                queue.append(contentsOf: list.filter { !known.contains($0.id) })
                queueChanged()
            }
            return
        }
        Task {
            let list = (try? await API.shared.watchList(playlistId: playlistId)) ?? fallback
            play(list, shuffled: shuffled)
        }
    }

    private func queueChanged() {
        if !upcomingPending {
            prepareUpcoming()
            prepareNextItem()
        }
        saveSession()
    }

    // MARK: - Transport

    private func load(_ i: Int) {
        guard queue.indices.contains(i) else { return }
        index = i
        forcedEnd = false
        // Pendant un mélange AutoMix, le chargement du suivant ne coupe pas la fin qui s'efface.
        if tailFadeStartedAt == nil { stopTail() }
        lockTimer?.invalidate(); lockTimer = nil
        rateRampFrom = nil
        mixAnalysis?.cancel(); mixPlanFor = nil; mixPlan = nil
        fadeInPending = false
        let song = queue[i]
        Library.shared.recordPlay(song)
        tapAt = Date()
        tapSong = song.id
        clock.position = 0
        clock.duration = Double(song.duration)
        usedHLS = false
        setError(nil)
        setPlaying(true)
        setBuffering(true)
        refreshPalette(song)
        updateNowPlaying()
        loadTask?.cancel()
        nextTask?.cancel()

        #if DEBUG
        let queuedIds = player.items().map { itemSong[ObjectIdentifier($0)] ?? "?" }
        Metrics.trace("· load \(song.title) [\(song.id)] ; file AVQueuePlayer = \(queuedIds)")
        #endif
        // Titre déjà en cours (on l'a touché à nouveau) : retour au début, sans rien recharger.
        if !song.isLive, let cur = player.currentItem, itemSong[ObjectIdentifier(cur)] == song.id, cur.status == .readyToPlay {
            tapCached = true
            let d = itemExpected[ObjectIdentifier(cur)] ?? cur.duration.seconds
            if d.isFinite && d > 0 { clock.duration = d }
            seek(to: 0)
            player.playImmediately(atRate: 1)
            upcomingPending = false
            prepareUpcoming()
            prepareNextItem()
            saveSession()
            return
        }
        // Le titre est déjà prêt dans la file AVQueuePlayer (préparé comme « suivant ») : on y saute.
        if let cur = player.currentItem, let next = player.items().dropFirst().first,
           itemSong[ObjectIdentifier(next)] == song.id, itemSong[ObjectIdentifier(cur)] != song.id {
            tapCached = true
            Metrics.trace("· chemin rapide : titre déjà préparé (statut \(next.status.rawValue), tampon \(next.isPlaybackLikelyToKeepUp))")
            player.advanceToNextItem()
            player.playImmediately(atRate: 1)
            applyLoudness(next)
            watchStart(next, song: song)
            let d = itemExpected[ObjectIdentifier(next)] ?? next.duration.seconds
            if d.isFinite && d > 0 { clock.duration = d }
            forgetItem(cur)
            // Le lecteur joue déjà : on prépare tout de suite le titre d'après (sinon il ne l'était jamais).
            upcomingPending = false
            prepareUpcoming()
            prepareNextItem()
        } else {
            // On coupe le son tout de suite (réactivité), l'élément reste en place pour l'enchaînement.
            player.pause()
            upcomingPending = true
            loadTask = Task { [weak self] in await self?.startStream(song) }
        }
        if index >= queue.count - 3 { extendWithRadio() }
        saveSession()
    }

    private func startStream(_ song: Song) async {
        // Titre téléchargé : lu depuis l'iPhone (instantané, sans réseau).
        let local = Downloads.localFile(song.id)
        let station = LiveRadio.station(songId: song.id)
        tapCached = (local != nil || station != nil) ? true : await API.shared.cachedStream(song.id) != nil
        do {
            let item: AVPlayerItem
            if let station {
                // Radio en direct : flux lu tel quel par AVPlayer.
                item = makeLiveItem(station, song: song)
            } else if let local {
                item = makeLocalItem(local, song: song)
            } else {
                let s = try await API.shared.stream(song.id)
                if Task.isCancelled || current?.id != song.id { return }
                if let t = tapAt { Metrics.trace("· flux prêt à +\(Int(Date().timeIntervalSince(t) * 1000)) ms") }
                guard let it = makeItem(s, song: song) else { throw API.APIError.noStream }
                item = it
            }
            if Task.isCancelled || current?.id != song.id { return }
            replacing = true
            // Élément en échec (radio coupée, flux refusé) : inutilisable, on vide le lecteur avant d'insérer.
            if let cur = player.currentItem, cur.status == .failed {
                for it in player.items() { forgetItem(it) }
                player.removeAllItems()
            }
            if let cur = player.currentItem {
                // Comme un enchaînement : on place le titre juste derrière celui en cours puis on avance.
                // (Remplacer brutalement l'élément en cours laisse AVPlayer bloqué plusieurs secondes.)
                for it in player.items() where it !== cur {
                    StreamResource.cancel(it.asset)
                    player.remove(it)
                }
                player.insert(item, after: cur)
                StreamResource.cancel(cur.asset)
                player.advanceToNextItem()
                let k = ObjectIdentifier(cur)
                itemObservers[k] = nil; itemSong[k] = nil; itemLoudness[k] = nil; itemExpected[k] = nil
            } else {
                player.insert(item, after: nil)
            }
            replacing = false
            applyLoudness(item)
            if isPlaying { player.playImmediately(atRate: 1) }
            watchStart(item, song: song)
        } catch {
            if Task.isCancelled { return }
            setError(error.localizedDescription)
            setBuffering(false)
            Metrics.log("échec lecture « \(song.title) » : \(error.localizedDescription)")
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if current?.id == song.id { next(auto: true) }
        }
    }

    /// Garde-fou : flux direct qui ne démarre pas (serveur qui bride, réseau lent) → repli HLS sans attendre.
    private func watchStart(_ item: AVPlayerItem, song: Song) {
        // Seulement le flux direct (chargeur Onde) : ni HLS, ni fichier téléchargé, ni radio.
        guard (item.asset as? AVURLAsset)?.url.scheme == StreamResource.scheme else { return }
        Task { [weak self, weak item] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard let self, let item, item === self.player.currentItem, self.current?.id == song.id,
                  self.isPlaying, !self.usedHLS, self.player.timeControlStatus != .playing else { return }
            Metrics.log("démarrage trop lent (statut \(item.status.rawValue)) : repli HLS — \(song.title)")
            self.hlsOnly.insert(song.id)
            self.recover(song, fresh: false)
        }
    }

    // MARK: - Préchargement du début des titres (démarrage instantané)

    /// Met en mémoire les premiers 256 Ko du flux d'un titre (aucun travail AVFoundation).
    func prewarm(_ videoId: String) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["ONDE_NOWARM"] == "1" { return }
        #endif
        Task {
            guard let s = await API.shared.cachedStream(videoId), let url = s.url else { return }
            HeadCache.shared.prefetch(url)
        }
    }

    private func makeItem(_ s: API.Stream, song: Song, forceHLS: Bool = false) -> AVPlayerItem? {
        let url: URL
        var wantHLS = forceHLS || ((hlsOnly.contains(song.id) || s.url.map(HeadCache.shared.isSlow) == true) && s.hls != nil)
        #if DEBUG
        if ProcessInfo.processInfo.environment["ONDE_FORCEHLS"] == "1", s.hls != nil { wantHLS = true }
        #endif
        if !wantHLS, let u = s.url { url = u } else if let h = s.hls { url = h; usedHLS = wantHLS || usedHLS } else { return nil }
        // Flux direct : octets récupérés par Onde en plages bornées (voir StreamLoader.swift).
        // HLS (repli) : lu directement par AVPlayer, comme avant.
        let asset = (url == s.url ? StreamResource.asset(for: url) : nil)
            ?? AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": API.visionUA]])
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 20
        item.audioTimePitchAlgorithm = .spectral   // vitesse ajustable (AutoMix calé) sans changer la hauteur
        let key = ObjectIdentifier(item)
        itemSong[key] = song.id
        if let db = s.loudnessDb { itemLoudness[key] = db }
        if url == s.url, let d = StreamResource.serverDuration(of: url), d > 0 { itemExpected[key] = d }
        itemObservers[key] = item.publisher(for: \.status)
            .receive(on: RunLoop.main)
            .sink { [weak self, weak item] st in
                guard let self, let item else { return }
                if st == .readyToPlay, let t = self.tapAt, item === self.player.currentItem {
                    Metrics.trace("· élément prêt à +\(Int(Date().timeIntervalSince(t) * 1000)) ms")
                }
                if st == .readyToPlay {
                    Metrics.log("durée lue par AVPlayer \(String(format: "%.1f", item.duration.seconds)) s ; serveur \(s.url.flatMap { StreamResource.serverDuration(of: $0) }.map { String(format: "%.1f", $0) } ?? "?") s — \(song.title)")
                }
                if st == .readyToPlay, let e = self.itemExpected[ObjectIdentifier(item)],
                   item.duration.seconds.isFinite, item.duration.seconds < e - 5 {
                    Metrics.log("durée tronquée (\(Int(item.duration.seconds)) s sur \(Int(e)) s) : repli HLS — \(song.title)")
                    self.hlsOnly.insert(song.id)
                    if item === self.player.currentItem {
                        self.recover(song, fresh: false)
                    } else {
                        self.player.remove(item)
                        self.forgetItem(item)
                        self.prepareNextItem()
                    }
                    return
                }
                if st == .readyToPlay, item === self.player.currentItem {
                    var d = item.duration.seconds
                    if let e = self.itemExpected[ObjectIdentifier(item)], !(d.isFinite && abs(d - e) < 3) { d = e }
                    if d.isFinite && d > 0 && abs(self.clock.duration - d) > 0.5 { self.clock.duration = d }
                    self.updateNowPlaying()
                } else if st == .failed {
                    if item === self.player.currentItem {
                        self.recover(song)
                    } else {
                        // Le titre préparé a échoué : on l'enlève, il sera chargé normalement.
                        self.player.remove(item)
                        Task { await Prefetcher.shared.forget(song.id) }
                    }
                }
            }
        return item
    }

    static let normalizeKey = "normalizeVolume"

    /// Réglage « Égaliser le volume » modifié : appliqué tout de suite au titre en cours.
    func volumeSettingChanged() {
        if let cur = player.currentItem { applyLoudness(cur) }
    }

    /// Élément lu depuis un fichier téléchargé.
    private func makeLocalItem(_ url: URL, song: Song) -> AVPlayerItem {
        let item = AVPlayerItem(asset: AVURLAsset(url: url))
        item.audioTimePitchAlgorithm = .spectral
        let key = ObjectIdentifier(item)
        itemSong[key] = song.id
        itemObservers[key] = item.publisher(for: \.status)
            .receive(on: RunLoop.main)
            .sink { [weak self, weak item] st in
                guard let self, let item else { return }
                if st == .readyToPlay, item === self.player.currentItem {
                    let d = item.duration.seconds
                    if d.isFinite && d > 0 { self.clock.duration = d }
                    self.updateNowPlaying()
                } else if st == .failed {
                    // Fichier abîmé : on le supprime et on repasse par le streaming.
                    Downloads.shared.remove(song.id)
                    if item === self.player.currentItem, self.current?.id == song.id, let i = self.queue.firstIndex(of: song) { self.load(i) }
                }
            }
        return item
    }

    // MARK: - Radio en direct

    private var liveMeta: LiveMetadata?

    private func makeLiveItem(_ st: LiveStation, song: Song) -> AVPlayerItem {
        let asset = AVURLAsset(url: st.url, options: ["AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": "Onde/1.0"]])
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 1   // direct : démarrage le plus rapide possible
        let key = ObjectIdentifier(item)
        itemSong[key] = song.id
        // Titre en cours annoncé par la radio → affiché sous le nom de la station.
        if let i = queue.firstIndex(where: { $0.id == song.id }) { queue[i].artists = [ArtistRef(name: st.tagline)] }
        let meta = LiveMetadata { [weak self] t in
            guard let self, let i = self.queue.indices.first(where: { self.queue[$0].id == song.id }), i == self.index else { return }
            if self.queue[i].artists.first?.name != t {
                self.queue[i].artists = [ArtistRef(name: t)]
                self.updateNowPlaying()
            }
        }
        liveMeta = meta
        let out = AVPlayerItemMetadataOutput(identifiers: nil)
        out.setDelegate(meta, queue: .main)
        item.add(out)
        itemObservers[key] = item.publisher(for: \.status)
            .receive(on: RunLoop.main)
            .sink { [weak self, weak item] status in
                guard let self, let item, item === self.player.currentItem else { return }
                if status == .readyToPlay {
                    self.updateNowPlaying()
                } else if status == .failed {
                    Metrics.log("radio « \(st.name) » indisponible : \(item.error?.localizedDescription ?? "?")")
                    self.setError("Radio indisponible pour le moment")
                    self.setBuffering(false)
                }
            }
        return item
    }

    private func applyLoudness(_ item: AVPlayerItem) {
        // Par défaut : volume d'origine (comme Apple Music sans « Égaliseur de volume »).
        // L'ancienne normalisation baissait la plupart des titres de 5 à 10 dB : son plus terne.
        guard UserDefaults.standard.bool(forKey: Self.normalizeKey) else {
            baseVolume = 1
            player.volume = fadeInPending && automixOn ? 0.12 : 1
            return
        }
        if let db = itemLoudness[ObjectIdentifier(item)] {
            // normalisation : on baisse les titres plus forts que la cible
            baseVolume = Float(pow(10, min(0, -db) / 20))
        } else {
            baseVolume = 1
        }
        player.volume = baseVolume * (fadeInPending && automixOn ? 0.12 : 1)
    }

    /// Insère le titre suivant dans AVQueuePlayer pour qu'il soit mis en mémoire tampon à l'avance.
    private func prepareNextItem() {
        nextTask?.cancel()
        #if DEBUG
        if ProcessInfo.processInfo.environment["ONDE_NONEXT"] == "1" { return }
        #endif
        guard repeatMode != .one, current?.isLive != true, let ni = nextIndex() else {
            trimQueuedItems()
            return
        }
        let song = queue[ni]
        let curId = current?.id
        // Un élément déjà en attente mais qui n'est plus le bon suivant (file modifiée) est retiré tout de suite :
        // sinon, si le titre se termine avant que le nouveau soit prêt, le lecteur enchaînerait sur l'ancien
        // (le son change mais l'écran garde le titre et la pochette d'avant).
        if let q = player.items().dropFirst().first, itemSong[ObjectIdentifier(q)] != song.id { trimQueuedItems() }
        nextTask = Task { [weak self] in
            let local = Downloads.localFile(song.id)
            var stream: API.Stream?
            if local == nil {
                guard let s = try? await API.shared.stream(song.id) else { return }
                stream = s
            }
            guard let self, !Task.isCancelled, self.current?.id == curId, let cur = self.player.currentItem else { return }
            let queued = self.player.items().dropFirst()
            if queued.count == 1, let q = queued.first, self.itemSong[ObjectIdentifier(q)] == song.id { return }
            self.trimQueuedItems()
            let made: AVPlayerItem? = local.map { self.makeLocalItem($0, song: song) } ?? stream.flatMap { self.makeItem($0, song: song) }
            guard let item = made, self.player.canInsert(item, after: cur) else { return }
            self.player.insert(item, after: cur)
            Metrics.trace("· suivant préparé : \(song.title) [\(song.id)]")
        }
    }

    private func trimQueuedItems() {
        guard let cur = player.currentItem else { return }
        for it in player.items() where it !== cur {
            player.remove(it)
            forgetItem(it)
        }
    }

    /// Vide la file AVQueuePlayer (changement de titre manuel).
    private func resetItems(except keep: ObjectIdentifier? = nil) {
        replacing = true
        player.pause()
        // Les éléments retirés continueraient à télécharger et occuperaient la connexion
        // au serveur audio : le nouveau titre attendrait. On coupe leur chargement.
        for it in player.items() where ObjectIdentifier(it) != keep {
            StreamResource.cancel(it.asset)
        }
        player.removeAllItems()
        replacing = false
        for k in Array(itemObservers.keys) where k != keep { itemObservers[k] = nil; itemSong[k] = nil; itemLoudness[k] = nil; itemExpected[k] = nil }
    }

    private func forgetItem(_ it: AVPlayerItem) {
        StreamResource.cancel(it.asset)
        let k = ObjectIdentifier(it)
        itemObservers[k] = nil
        itemSong[k] = nil
        itemLoudness[k] = nil
        itemExpected[k] = nil
    }

    private func nextIndex() -> Int? {
        if index + 1 < queue.count { return index + 1 }
        if repeatMode == .all, !queue.isEmpty { return 0 }
        return nil
    }

    /// Précharge flux, paroles, couleurs et pochettes des titres à venir.
    private func prepareUpcoming() {
        guard index >= 0, current?.isLive != true else { return }
        #if DEBUG
        if ProcessInfo.processInfo.environment["ONDE_NOUPCOMING"] == "1" { return }
        #endif
        let next = Array(queue.dropFirst(index + 1).prefix(3))
        Task { await Prefetcher.shared.upcoming(next.map(\.id)) }
        if let n = next.first {
            Task.detached(priority: .utility) {
                _ = await LyricsService.shared.lyrics(for: n)
            }
            if let u = n.thumb { Task { _ = await ImagePipeline.shared.palette(u) } }
        }
        if let cur = current { Task.detached(priority: .userInitiated) { _ = await LyricsService.shared.lyrics(for: cur) } }
        ImagePipeline.shared.prefetch(next.compactMap(\.thumb), px: 1080)
    }

    private func statusChanged(_ st: AVPlayer.TimeControlStatus) {
        setBuffering(isPlaying && st != .playing)
        if st == .playing {
            if upcomingPending {
                upcomingPending = false
                prepareUpcoming()
                prepareNextItem()
            }
            if let t = tapAt, let id = tapSong, id == current?.id {
                let ms = Int(Date().timeIntervalSince(t) * 1000)
                Metrics.log("appui → premier son : \(ms) ms\(tapCached ? " (flux en cache)" : " (flux résolu à la volée)") — \(current?.title ?? "")")
                tapAt = nil
            }
            if let e = endedAt {
                Metrics.log("enchaînement : \(Int(Date().timeIntervalSince(e) * 1000)) ms de blanc — \(current?.title ?? "")")
                endedAt = nil
            }
        }
        updateNowPlaying()
    }

    /// AVQueuePlayer est passé tout seul au titre préparé : on met l'interface à jour.
    private func currentItemChanged(_ item: AVPlayerItem?) {
        forcedEnd = false
        guard !replacing, let item else { return }
        guard let id = itemSong[ObjectIdentifier(item)], id != current?.id else { return }
        // Enchaînement automatique : le titre suivant monte en douceur (AutoMix).
        fadeInPending = true
        if sleepEndOfTrack {
            sleepEndOfTrack = false
            player.pause()
            setPlaying(false)
            Metrics.log("minuteur de sommeil : fin du titre, pause")
        }
        // Le titre qui joue doit toujours être celui affiché.
        let ni: Int
        if let n = nextIndex(), queue[n].id == id {
            ni = n
        } else if let n = queue.indices.first(where: { $0 > index && queue[$0].id == id }) ?? queue.firstIndex(where: { $0.id == id }) {
            ni = n
        } else {
            // Élément périmé (plus dans la file) : on charge le vrai suivant.
            Metrics.log("élément inattendu dans le lecteur : on recharge le bon titre")
            if let n = nextIndex() { load(n) } else { pause() }
            return
        }
        index = ni
        let song = queue[ni]
        Library.shared.recordPlay(song)
        clock.position = 0
        let d = itemExpected[ObjectIdentifier(item)] ?? item.duration.seconds
        clock.duration = d.isFinite && d > 0 ? d : Double(song.duration)
        setError(nil)
        usedHLS = false
        applyLoudness(item)
        watchStart(item, song: song)
        refreshPalette(song)
        updateNowPlaying()
        // nettoie les observateurs des éléments terminés
        let live = Set(player.items().map { ObjectIdentifier($0) })
        for k in itemObservers.keys where !live.contains(k) { itemObservers[k] = nil; itemSong[k] = nil; itemLoudness[k] = nil; itemExpected[k] = nil }
        prepareUpcoming()
        prepareNextItem()
        if index >= queue.count - 3 { extendWithRadio() }
        saveSession()
    }

    private func itemEnded(_ item: AVPlayerItem?) {
        guard let item, item === player.currentItem else { return }
        // Une radio en direct ne « finit » pas : flux coupé → on se reconnecte à la même station.
        if current?.isLive == true {
            Metrics.log("radio coupée : reconnexion")
            load(index)
            return
        }
        endedAt = Date()
        if repeatMode == .one {
            seek(to: 0)
            player.play()
            return
        }
        // Rien de préparé derrière : on charge le suivant (ou on prolonge avec la radio).
        if player.items().count <= 1 {
            next(auto: true)
        }
    }

    private func applyRepeatMode() {
        player.actionAtItemEnd = repeatMode == .one ? .pause : .advance
        if index >= 0 { prepareNextItem() }
    }

    /// Flux coupé ou refusé : on réessaie en HLS (lu nativement par AVPlayer) à la même position.
    /// `fresh: false` (flux lent ou tronqué) : l'adresse HLS déjà connue suffit, sans nouvelle requête.
    private func recover(_ song: Song, fresh: Bool = true) {
        guard current?.id == song.id else { return }
        let pos = clock.position
        Task {
            let known = fresh ? nil : await API.shared.cachedStream(song.id)
            let stream: API.Stream? = if let known, known.hls != nil { known } else { try? await API.shared.stream(song.id, fresh: true) }
            guard !usedHLS, let s = stream, s.hls != nil,
                  current?.id == song.id, let item = makeItem(s, song: song, forceHLS: true) else {
                errorMessage = "Lecture impossible"
                next(auto: true)
                return
            }
            usedHLS = true
            Metrics.log("repli HLS pour « \(song.title) »")
            replacing = true
            if let cur = player.currentItem, cur.status != .failed {
                // Comme startStream : insérer derrière l'élément en cours puis avancer (sans blocage d'AVPlayer).
                for it in player.items() where it !== cur { player.remove(it); forgetItem(it) }
                player.insert(item, after: cur)
                player.advanceToNextItem()
                forgetItem(cur)
            } else {
                resetItems(except: ObjectIdentifier(item))
                player.insert(item, after: nil)
            }
            replacing = false
            if pos > 1 { _ = await player.seek(to: CMTime(seconds: pos, preferredTimescale: 600)) }
            if isPlaying { player.playImmediately(atRate: 1) }
            prepareNextItem()
        }
    }

    func play() {
        if player.currentItem == nil, index >= 0 { load(index); return }
        // Radio en direct mise en pause : on repart du direct, pas de là où on s'était arrêté.
        if current?.isLive == true, !isPlaying { load(index); return }
        // Changement de titre en cours (élément précédent encore en place) : on ne relance pas l'ancien son.
        if let cur = player.currentItem, let c = current, itemSong[ObjectIdentifier(cur)] != c.id {
            if loadTask == nil || loadTask?.isCancelled == true || !isPlaying { load(index) } else { setPlaying(true) }
            return
        }
        setPlaying(true)
        player.play()
        updateNowPlaying()
    }

    func pause() {
        setPlaying(false)
        setBuffering(false)
        stopTail()
        rateRampFrom = nil
        player.pause()
        updateNowPlaying()
        saveSession()
    }

    func toggle() { isPlaying ? pause() : play() }

    func next(auto: Bool = false) {
        if auto && repeatMode == .one {
            seek(to: 0)
            player.play()
            return
        }
        if let ni = nextIndex() {
            load(ni)
        } else if auto {
            if autoplay { extendWithRadio(thenPlay: true) } else { pause(); seek(to: 0) }
        }
    }

    func previous() {
        if clock.position > 3 { seek(to: 0); return }
        if index > 0 { load(index - 1) } else { seek(to: 0) }
    }

    func seek(to t: Double) {
        if current?.isLive == true { return }
        seeking = true
        stopTail()
        clock.position = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                self?.seeking = false
                self?.updateNowPlaying()
            }
        }
    }

    /// Quand la file se termine : on prolonge avec la radio du dernier titre (comme une vraie app).
    private func extendWithRadio(thenPlay: Bool = false) {
        guard autoplay, !radioLoading, let last = queue.last, !last.isLive else { return }
        radioLoading = true
        Task {
            defer { radioLoading = false }
            guard let list = try? await API.shared.radio(last.id) else { return }
            let known = Set(queue.map(\.id))
            let fresh = list.filter { !known.contains($0.id) }
            guard !fresh.isEmpty else { return }
            queue.append(contentsOf: fresh.prefix(25))
            if thenPlay { load(index + 1) } else { queueChanged() }
        }
    }

    private func refreshPalette(_ song: Song) {
        guard let url = song.thumb else { return }
        if let p = ImagePipeline.shared.cachedPalette(url) {
            if p != palette { withAnimation(.easeInOut(duration: 0.9)) { palette = p } }
            return
        }
        Task {
            if let p = await ImagePipeline.shared.palette(url), current?.id == song.id, p != palette {
                withAnimation(.easeInOut(duration: 0.9)) { palette = p }
            }
            updateNowPlaying()
        }
    }

    // MARK: - Reprise au lancement (le mini-lecteur réapparaît instantanément)

    private struct Saved: Codable {
        var queue: [Song]
        var index: Int
        var shuffle: Bool
        var repeatMode: RepeatMode
    }

    private func saveSession() {
        guard index >= 0 else { return }
        let lo = max(0, index - 20)
        let slice = Array(queue[lo..<min(queue.count, index + 80)])
        DiskCache.save(Saved(queue: slice, index: index - lo, shuffle: shuffle, repeatMode: repeatMode), "player-session")
    }

    private func restoreSession() {
        guard let s = DiskCache.load(Saved.self, "player-session"), s.queue.indices.contains(s.index) else { return }
        queue = s.queue
        index = s.index
        shuffle = s.shuffle
        // « Répéter ce titre » ne survit pas à la fermeture de l'app : sinon on croit que les titres ne changent plus.
        repeatMode = s.repeatMode == .one ? .off : s.repeatMode
        clock.duration = Double(s.queue[s.index].duration)
        if let u = s.queue[s.index].thumb, let p = ImagePipeline.shared.cachedPalette(u) { palette = p } else { refreshPalette(s.queue[s.index]) }
        // flux du titre en cours prêt avant même l'appui sur lecture
        Task { await Prefetcher.shared.upcoming(Array(s.queue.dropFirst(s.index).prefix(2)).map(\.id)) }
    }
}
