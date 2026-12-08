import AVFoundation
import AppKit
import Observation
import VeraEars
import VeraMusic
import HermesBridge

/// Music inside Vera on the Mac: the same library as the phone (VeraMusic) — what Hermes downloads into its workspace
/// (`soulseek/`, catalog `каталог.json`), read in place; the phone gets the same files as a mirror. Played by Vera
/// herself, so she sets its loudness: full while she waits for «Привет, Вера», low while she is active and listens, lower
/// while she speaks (`follow`). The Mac's other sound (Spotify, a browser) is not touched.
@MainActor @Observable
final class MacMusic {
    /// Loudness of the music by Vera's state (0…1): waits, listens, speaks.
    static let levels = (waiting: Float(1.0), listening: Float(0.15), speaking: Float(0.10))

    let workspace: URL
    /// Tracks the phone sync found to be another track (scripts/phone-music/stage.py): left out here too.
    let rejected: URL
    private(set) var library = MusicLibrary([])
    var tracks: [LibraryTrack] { library.tracks }
    private(set) var current: LibraryTrack?
    private(set) var playing = false
    private(set) var problem: String?
    /// The level Vera asks for now.
    private(set) var level: Float = 1
    /// The owner's own loudness on top of Vera's level: «Вера, громче / тише» (steps of a quarter).
    private(set) var gain: Float = 1

    @ObservationIgnored private var queue = MusicQueue()
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let player = AVAudioPlayerNode()
    @ObservationIgnored private var file: AVAudioFile?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var ramp: Task<Void, Never>?
    /// Plays per track (`PlayCounts`), saved in Vera's data; `counted` — the current start of the track is counted.
    private(set) var plays: PlayCounts
    /// The current track's cover, loaded by the player when the track becomes current (not by each view: the board
    /// and the library show the same picture, and a view's own loading left the board's cover empty).
    private(set) var cover: CGImage?
    @ObservationIgnored private var coverFor: URL?
    @ObservationIgnored private let playsFile: URL
    @ObservationIgnored private var counted = false
    /// Where in the file the current start began (a track restored at its place plays on from there).
    @ObservationIgnored private var offset: Double = 0
    /// The restored track's place, while it waits paused and unscheduled (`file` is nil until ▶).
    @ObservationIgnored private var pausedAt: Double = 0

    init(dataRoot: URL) {
        workspace = dataRoot.appending(path: "hermes/workspace")
        rejected = dataRoot.appending(path: "phone-music-rejected.json")
        playsFile = dataRoot.appending(path: "music-plays.json")
        plays = PlayCounts.load(playsFile)
        engine.attach(player)
        queue.setShuffle(shuffling, current: nil)
        Self.feedEcho(engine.mainMixerNode)
        // The library on disk changes all day (the pull from the core brings tracks, the cleanup removes doubles):
        // re-read it every 5 minutes, so the board's count is today's, not the launch's.
        Task { [weak self] in
            while !Task.isCancelled {
                await self?.scan()
                self?.restoreLast()
                try? await Task.sleep(for: .seconds(300))
            }
        }
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                self?.countPlay()
                if self?.playing == true { self?.saveLast() }
            }
        }
    }

    /// What plays, as it is rendered — for the microphone to take out of what it hears (VeraEars, EchoReference). The
    /// tap runs on the audio thread: set up outside the main actor, so its block is not taken for main-actor code.
    nonisolated private static func feedEcho(_ mixer: AVAudioMixerNode) {
        mixer.installTap(onBus: 0, bufferSize: 2048, format: nil) { @Sendable buffer, when in
            EchoReference.shared.write(buffer, at: when)
        }
    }

    /// Re-reads Vera's catalog (it grows as Hermes downloads).
    func scan() async {
        library = MusicLibrary(await MusicSources.soulseek(workspace: workspace, rejected: rejected))
        queue.refresh(library)
        if let c = current { current = library.tracks.first { $0.url == c.url } ?? c }
    }

    /// The track's key in `plays`: its path inside the library (`музыка/<file>`).
    func playKey(_ t: LibraryTrack) -> String {
        let root = workspace.appending(path: "soulseek").standardizedFileURL.path + "/"
        let path = t.url.standardizedFileURL.path
        return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : t.url.lastPathComponent
    }

    func playCount(_ t: LibraryTrack) -> Int { plays.plays(playKey(t)) }

    /// Counts the current start of the track once it has played long enough (`PlayCounts.threshold`).
    private func countPlay() {
        guard playing, !counted, let c = current, let need = PlayCounts.threshold(length: c.seconds), position >= need
        else { return }
        counted = true
        plays.add(playKey(c))
        plays.save(playsFile)
    }

    func openFolder() { NSWorkspace.shared.open(workspace.appending(path: "soulseek/музыка")) }

    /// Seconds played of the current track.
    var position: Double {
        guard let file else { return current == nil ? 0 : pausedAt }
        guard let node = player.lastRenderTime, let t = player.playerTime(forNodeTime: node) else { return offset }
        return offset + Double(t.sampleTime) / file.processingFormat.sampleRate
    }

    /// Starts a track; `list` is the queue it was picked from (an album, an artist, the search, «Моё любимое»).
    func play(_ t: LibraryTrack, from list: [LibraryTrack]? = nil) {
        queue.start(t, from: list, library: library)
        counted = false
        start(t, forward: true)
    }

    /// Plays `t`, or — if its file does not open (empty, broken: the catalog says «скачано» about a failed download) —
    /// the nearest one after it (`forward`) or before it that does. Without this a broken track stopped the player
    /// with the old track still current, and every «дальше» ran into the same file again.
    private func start(_ t: LibraryTrack, forward: Bool, at seconds: Double = 0) {
        generation += 1
        let gen = generation
        player.stop()
        var candidate: LibraryTrack? = t
        var skipped: [String] = []
        while let c = candidate, skipped.count < 20 {
            do {
                let f = try AVAudioFile(forReading: c.url)
                if c != current { counted = false }
                file = f; current = c
                loadCover()
                let rate = f.processingFormat.sampleRate
                let from = c == t ? AVAudioFramePosition(max(0, seconds) * rate) : 0
                let frames = f.length - from
                offset = Double(from) / rate; pausedAt = 0
                problem = skipped.isEmpty ? nil : "пропустила — файл не открывается: \(skipped.joined(separator: ", "))"
                // Connected at the file's own rate: the mixer converts once to the output.
                engine.disconnectNodeOutput(player)
                engine.connect(player, to: engine.mainMixerNode, format: f.processingFormat)
                if !engine.isRunning { try engine.start() }
                player.volume = level * gain
                guard frames > 0 else { throw CocoaError(.fileReadCorruptFile) }
                player.scheduleSegment(f, startingFrame: from, frameCount: AVAudioFrameCount(frames), at: nil,
                                       completionCallbackType: .dataPlayedBack) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, gen == self.generation else { return }
                        self.next()
                    }
                }
                player.play()
                playing = true
                saveLast()
                return
            } catch {
                skipped.append(c.url.lastPathComponent)
                candidate = forward ? queue.after(c) : queue.before(c, position: 0)
            }
        }
        current = t; file = nil; playing = false
        problem = "не играет — файл не открывается: \(skipped.joined(separator: ", "))"
    }

    // MARK: The Yandex collection and the likes (plugin vera-music in the core)

    /// How the player reaches the core: `plugin.vera-music.<method>` through the board's gateway (nil — no connection).
    @ObservationIgnored var core: ((String, [String: JSONValue]) async -> JSONValue?)?
    /// The owner's collection; nil until the core answers (or when it has none).
    private(set) var collection: MusicCollection?
    /// What a button sent to the core last: «альбом в очереди: 7 треков» or why not.
    private(set) var coreNote: String?
    @ObservationIgnored private var collectionTask: Task<Void, Never>?

    var collectionView: CollectionView? { collection.map { CollectionView($0, library: library) } }

    /// Asks the core for the collection now and every minute (likes made on the phone come over).
    func startCollection() {
        guard collectionTask == nil else { return }
        collectionTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshCollection()
                // Until the first answer (the gateway may still be connecting) — soon again; then once a minute.
                try? await Task.sleep(for: .seconds(self?.collection == nil ? 5 : 60))
            }
        }
    }

    func refreshCollection() async {
        guard let core, let reply = await core("collection", [:]), reply["ok"]?.bool == true,
              let data = try? JSONEncoder().encode(reply),
              let c = try? JSONDecoder().decode(MusicCollection.self, from: data) else { return }
        collection = c
    }

    func isLiked(_ t: LibraryTrack) -> Bool { collection?.isLiked(t) ?? false }

    /// ♥ on a track: the shared likes in the core (the phone sees it within a minute). Only tracks from the catalog
    /// have an id to like by.
    func toggleLike(_ t: LibraryTrack) {
        guard let id = t.yandexId, var c = collection else { return }
        let on = !c.likes.contains(id)
        if on { c.likes.insert(id, at: 0) } else { c.likes.removeAll { $0 == id } }
        collection = c
        Task {
            if await core?("like", ["id": .string(id), "on": .bool(on)])?["ok"]?.bool != true {
                coreNote = "лайк не дошёл до ядра — верну, как было"
                await refreshCollection()
            }
        }
    }

    /// «скачать альбом»: the core puts the album's missing tracks in its download queue; they come with the music pull.
    func requestAlbum(_ a: MusicCollection.Album) {
        coreNote = "«\(a.title)»: прошу ядро…"
        Task {
            let r = await core?("album_request", ["id": .string(a.id)])
            if r?["ok"]?.bool == true {
                let added = Int(r?["added"]?.number ?? 0)
                coreNote = added > 0 ? "«\(a.title)»: \(added) в очереди закачки — приедут сами" : "«\(a.title)»: всё уже есть или в очереди"
            } else {
                coreNote = "«\(a.title)»: " + (r?["error"]?.string ?? "ядро не ответило")
            }
            await refreshCollection()
        }
    }

    /// Shuffle of the queue, remembered (the phone's key, as there).
    private(set) var shuffling = UserDefaults.standard.bool(forKey: "vera.music.shuffle")
    func toggleShuffle() {
        shuffling.toggle()
        UserDefaults.standard.set(shuffling, forKey: "vera.music.shuffle")
        queue.setShuffle(shuffling, current: current)
    }

    /// «Вера, играй»: plays on (or starts «Моё любимое») — nothing when already playing.
    func resume() { if !playing { toggle() } }
    /// «Вера, стоп».
    func pause() { if playing { toggle() } }
    /// «Вера, громче / тише»: a quarter up or down, never silent.
    func louder() { setGain(min(1, gain + 0.25)) }
    func quieter() { setGain(max(0.25, gain - 0.25)) }
    private func setGain(_ g: Float) { gain = g; ramp?.cancel(); player.volume = level * gain }

    func toggle() {
        if playing { player.pause(); playing = false; saveLast(); return }
        if let c = current, file == nil { start(c, forward: true, at: pausedAt); return }
        guard current != nil else {
            let all = library.playlists.first?.tracks ?? []
            if let first = shuffling ? all.randomElement() : all.first { play(first, from: all) }
            return
        }
        if !engine.isRunning { try? engine.start() }
        player.play(); playing = true
    }

    func next() {
        guard let c = current else { return }
        if let t = queue.after(c) { start(t, forward: true) } else { generation += 1; player.stop(); playing = false }
    }

    func previous() {
        guard let c = current else { return }
        counted = false
        start(queue.before(c, position: position) ?? c, forward: false)
    }

    /// Moves within the current track; keeps playing or paused as it was, and the play stays counted once.
    func seek(to seconds: Double) {
        guard let c = current else { return }
        let to = min(max(0, seconds), max(0, c.seconds - 1))
        guard file != nil else { pausedAt = to; saveLast(); return }
        let was = playing
        start(c, forward: true, at: to)
        if !was, current == c { player.pause(); playing = false; saveLast() }
    }

    private func loadCover() {
        guard let url = current?.url, url != coverFor else { return }
        coverFor = url
        cover = nil
        Task { [weak self] in
            let p = await MusicArtwork.shared.picture(for: url, pixels: 256)
            guard let self, self.coverFor == url else { return }
            self.cover = p?.image
        }
    }

    // MARK: The last track — the Mac's own (the phone keeps its own), so «играй» after a restart goes on from there.

    private static let lastKey = "vera.mac.music.last"

    private func saveLast() {
        guard let c = current else { return }
        UserDefaults.standard.set(["path": playKey(c), "at": position], forKey: Self.lastKey)
    }

    /// After the first scan: the last track comes back paused at its place; ▶ or «Вера, играй» plays on from there.
    private func restoreLast() {
        guard current == nil, let saved = UserDefaults.standard.dictionary(forKey: Self.lastKey),
              let path = saved["path"] as? String,
              let t = library.tracks.first(where: { playKey($0) == path }) else { return }
        queue.start(t, from: nil, library: library)
        current = t
        loadCover()
        pausedAt = min(max(0, saved["at"] as? Double ?? 0), max(0, t.seconds - 1))
    }

    /// Vera's state → the music's loudness, ramped (down fast, back up a little slower).
    func follow(active: Bool, speaking: Bool) {
        let target = speaking ? Self.levels.speaking : active ? Self.levels.listening : Self.levels.waiting
        guard target != level else { return }
        let from = player.volume / max(gain, 0.01)
        level = target
        ramp?.cancel()
        let seconds = target < from ? 0.25 : 0.8
        ramp = Task { [weak self] in
            let steps = 20
            for i in 1...steps {
                try? await Task.sleep(for: .seconds(seconds / Double(steps)))
                guard !Task.isCancelled, let self else { return }
                self.player.volume = (from + (target - from) * Float(i) / Float(steps)) * self.gain
            }
        }
    }
}
