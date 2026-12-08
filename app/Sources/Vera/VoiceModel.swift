import AppKit
import AVFoundation
import Foundation
import Observation
import HermesBridge
import PhoneWire
import VeraEars
import SileroVoice

/// Vera's own ears and mouth for the main session — a live conversation, not recorded pieces.
/// Ears: the microphone with echo cancellation, Silero VAD for where a phrase begins and ends (silence — mechanics,
/// not meaning), and GigaAM v4 from the box reading the phrase while it is said. Nothing outside the app is
/// used: no Siri, no Dictation, no Apple speech service. The mouth speaks the answer sentence by sentence while the
/// agent is still writing it; starting to talk while Vera speaks stops her and interrupts the turn (barge-in).
/// Hermes' own voice (`voice.record`) is not used: it would open the microphone in the gateway's Python process.
@MainActor @Observable
final class VoiceModel {
    enum Phase: Equatable { case idle, listening, speaking }

    /// Two layers on one microphone stream.
    /// **Recording** (`background`, its own switch, on by default and remembered): the microphone is open and everything
    /// recognised is written to the background transcript (`ears/background-*.jsonl`) — never sent; other apps' sound
    /// is not ducked. **Vera** (its own switch, ⌘L): inactive — she sends nothing and waits for the key phrase («Привет, Вера, …»,
    /// `WakePhrase`); active — a conversation, every phrase goes to the agent (and is
    /// still recorded). The key phrase makes her active and its rest goes to the agent. Active goes back to inactive
    /// after `wakeIdle` seconds with nothing said, heard or running, or by the switch. With recording off the microphone
    /// is open only while Vera is active.
    /// `mode`: `.background` — open, Vera inactive; `.direct` — open, Vera active; `.off` — closed.
    enum Mode: Equatable { case off, direct, background }
    private(set) var mode: Mode = .off { didSet { if mode != oldValue { music.follow(active: mode == .direct, speaking: speaking) } } }
    /// Recording is switched on (the microphone stays open under a conversation and keeps writing).
    private(set) var background = UserDefaults.standard.object(forKey: "vera.ears.recording") as? Bool ?? true {
        didSet { UserDefaults.standard.set(background, forKey: "vera.ears.recording") }
    }
    /// Vera is active: every phrase goes to the agent.
    var active: Bool { mode == .direct }
    var listening: Bool { mode != .off }
    /// The loudness a background phrase must reach, dBFS (median level of the phrase).
    var thresholdDB: Double = UserDefaults.standard.object(forKey: "vera.ears.threshold") as? Double ?? -45 {
        didSet { UserDefaults.standard.set(thresholdDB, forKey: "vera.ears.threshold") }
    }
    private(set) var lastLoudness: Loudness?
    /// The last phrase written in background, how many were written, and how many opened the conversation.
    private(set) var lastBackground: (text: String, db: Double)?
    private(set) var backgroundCount = 0
    private(set) var wakes = 0
    /// Vera was made active by the key word (not by the switch).
    private(set) var woke = false
    static let wakeIdle: TimeInterval = 30
    @ObservationIgnored private var lastActivity = Date()
    @ObservationIgnored private var idleWatch: Task<Void, Never>?
    @ObservationIgnored private lazy var backgroundLog = BackgroundTranscript(directory: chat.board.runtime.dataRoot.appending(path: "ears"))
    private(set) var speaking = false {
        didSet { if speaking != oldValue { music.follow(active: mode == .direct, speaking: speaking) } }
    }
    var phase: Phase { speaking ? .speaking : listening ? .listening : .idle }
    /// The phrase being said, as the ears read it so far.
    private(set) var partial = ""
    private(set) var hearing = false
    private(set) var level: Float = 0
    private(set) var problem: String?
    private(set) var echoCancelling: Bool?
    /// The last phrase heard and the last one spoken (the board's voice tile).
    private(set) var lastHeard: String?
    private(set) var lastSpoken: String?
    /// The last phrase's length and how long the ears took to finish it after it ended.
    private(set) var lastTiming: (seconds: Double, decodeMs: Int)?
    private(set) var loadMs: Int?
    /// Signals of this run: phrases heard, times Vera was talked over.
    private(set) var phrases = 0
    private(set) var interruptions = 0
    private(set) var firstPartialMs: Int?
    /// Smart Turn's last word: probability the phrase was finished and whether it ended it; `holding` — the ears
    /// wait for the speaker to go on.
    private(set) var lastTurn: (probability: Double, finished: Bool)?
    private(set) var holding = false
    /// Smart Turn's last words (oldest first, up to 8) — the analyzer card's history.
    private(set) var turnHistory: [Double] = []
    /// Smart Turn is in the box (the mouth's build has it).
    var smartTurn: Bool { earsRuntime.map { FileManager.default.fileExists(atPath: $0.smartTurnModel.path) } ?? false }
    /// The engines compared over the last week (from the ears' journal).
    private(set) var comparison: [String: EarsJournal.Summary] = [:]
    var speakReplies = true
    /// The engine: GigaAM v4, the only one in the box.
    let engine: EarsEngine = .gigaam
    /// GigaAM v4 runs as a stream (the box has the streaming export), else re-reads the phrase.
    var streaming: Bool { earsRuntime?.streamDir != nil }

    let chat: ChatModel
    /// Music played by Vera herself (`MacMusic`): its loudness follows her — quiet while she is active.
    let music: MacMusic
    /// Vera's browser on the Mac (`MacBrowser`): Hermes fills forms in it, the owner finishes (CAPTCHA, the last button).
    let browser: MacBrowser
    /// The same browser for the core on the server: its port and `mac_browser` requests through the SSH link.
    let browserBridge: BrowserBridge
    /// The owner's shorts for the core (plugin vera-mac): cut, framed and captioned here.
    let videoBridge: VideoBridge
    /// The Mac's own settings for the core (`mac_control`).
    let controlBridge: ControlBridge
    let earsRuntime = EarsRuntime.resolve()
    /// «Сводка»: offered when the owner is at the Mac, told after his «да».
    @ObservationIgnored private(set) lazy var summary = SummaryModel(voice: self)
    @ObservationIgnored private lazy var ears: EarsSession? = earsRuntime.map(EarsSession.init)
    /// Silero (voice baya) from the box; without it, the system voice.
    let mouthRuntime = MouthRuntime.resolve()
    @ObservationIgnored private var mouth: Mouth?
    var speed: Double = UserDefaults.standard.object(forKey: "vera.mouth.speed") as? Double ?? 1.05 {
        didSet { UserDefaults.standard.set(speed, forKey: "vera.mouth.speed"); mouth?.speed = Float(speed) }
    }
    /// The answer's text as far as it has been spoken, per transcript item: the text appears with the voice.
    private(set) var revealed: [Int: String] = [:]
    /// The live picture: the microphone's outline (a point per 20 ms, with whether the VAD heard speech) and the
    /// mouth's sentences (outline per 20 ms of audio, when it started, how fast it plays). Last few seconds only.
    struct MicPoint { let t: Double; let v: Float; let speech: Bool }
    /// A spectrogram column (`Spectrum.bands` dBFS, low to high) and when it was heard.
    struct SpecColumn { let t: Double; let bands: [Float] }
    struct MouthClip { let start: Double; let peaks: [Float]; let seconds: Double }
    @ObservationIgnored private(set) var micTrace: [MicPoint] = []
    @ObservationIgnored private(set) var specTrace: [SpecColumn] = []
    @ObservationIgnored private(set) var mouthTrace: [MouthClip] = []
    /// Bumped on every new piece of the microphone's picture (the views redraw from the traces above) — about ten
    /// times a second while the microphone is open.
    private(set) var liveTick = 0
    /// Bumped when a sentence of Vera's voice begins (`mouthTrace`): the sphere and the ring follow it, not the
    /// microphone, so they are not rebuilt on every chunk the microphone hears.
    private(set) var mouthTick = 0
    @ObservationIgnored private var replyOpen = false
    @ObservationIgnored private var spokeThisReply = false
    @ObservationIgnored private let synth = AVSpeechSynthesizer()
    @ObservationIgnored private let synthDelegate = SynthDelegate()
    /// Silero v5_6 on the Mac: emphasis and question marks in the spoken line reach the voice.
    @ObservationIgnored private var chunker = SpeechChunker(keepStress: true)
    /// Which part of the answer is for the voice (`<say>…</say>`, or all of it).
    @ObservationIgnored private var spoken = SpokenReply()
    @ObservationIgnored private var phraseStarted: Date?
    /// «Привет, Вера» was heard in the words of the phrase still being said: Vera woke without waiting for its end.
    @ObservationIgnored private var wokeInPhrase = false
    /// The phrase began while Vera was speaking, and whether it interrupted her: one that began over her and did not
    /// is what is left of her own voice after the echo canceller — it goes nowhere.
    @ObservationIgnored private var overHer = false
    @ObservationIgnored private var interruptedHer = false
    /// The levels of a phrase that began over her (time, rms): she is interrupted when the last `bargeWindow` of it is
    /// over the threshold — not by one loud chunk, which her own voice leaves while the canceller settles on its start.
    @ObservationIgnored private var bargeLevels: [(t: Date, rms: Float)] = []
    static let bargeWindow = 0.4
    /// Times her voice was stopped (barge-in, «замолчать», ⌘L): what she was saying was cut.
    @ObservationIgnored private var stops = 0
    @ObservationIgnored private var partialCount = 0
    @ObservationIgnored private lazy var journal = EarsJournal(directory: chat.board.runtime.dataRoot.appending(path: "ears"))

    init(chat: ChatModel) {
        self.chat = chat
        music = MacMusic(dataRoot: chat.board.runtime.dataRoot)
        browser = MacBrowser(dataRoot: chat.board.runtime.dataRoot)
        browser.watch()
        browserBridge = BrowserBridge(board: chat.board, browser: browser)
        browserBridge.start()
        videoBridge = VideoBridge(board: chat.board)
        videoBridge.start()
        controlBridge = ControlBridge(board: chat.board)
        controlBridge.start()
        // The Yandex collection and the shared likes live in the core (plugin vera-music): the player asks through the
        // board's gateway.
        let board = chat.board
        music.core = { method, params in
            guard board.gatewayState == .connected else { return nil }
            return try? await board.quietCall("plugin.vera-music." + method, params, timeout: .seconds(30))
        }
        music.startCollection()
        synth.delegate = synthDelegate
        if let rt = mouthRuntime {
            let m = Mouth(runtime: rt)
            m.speed = Float(speed)
            m.onSentence = { [weak self] s in Task { @MainActor in self?.sentenceStarted(s) } }
            m.onIdle = { [weak self] in Task { @MainActor in self?.speechFinished() } }
            m.onError = { [weak self] e in Task { @MainActor in self?.problem = "Голос: \(e)" } }
            m.warm()
            mouth = m
        }
        synthDelegate.onIdle = { [weak self] in Task { @MainActor in self?.speechFinished() } }
        chat.onAssistant = { [weak self] e in self?.assistant(e) }
        chat.onRequest = { [weak self] r in self?.question(r) }
        refreshComparison()
    }

    func refreshComparison() {
        comparison = EarsJournal.summarize(journal.read())
    }

    var voiceName: String {
        if let rt = mouthRuntime { return "Silero \(rt.speaker)" }
        return AVSpeechSynthesisVoice(language: "ru-RU")?.name ?? "системный"
    }

    // MARK: Listening

    /// Vera's switch (⌘L): active ↔ inactive; becoming active she answers with the short sound, as on the key word: a
    /// spoken «Слушаю.» lay over the owner's first words. With recording off, becoming inactive closes the microphone.
    func toggle() async {
        switch mode {
        case .direct: woke = false; idleWatch?.cancel(); if background { mode = .background } else { stop(send: true) }
        case .background: activate(woke: false); Self.chime(); summary.noteWake()
        case .off: await listen(.direct); if mode == .direct { activate(woke: false); Self.chime(); summary.noteWake() }
        }
    }

    /// Recording's switch: the always-open microphone that writes everything, on or off (remembered).
    func toggleBackground() async {
        background.toggle()
        if background {
            if mode == .off { await listen(.background) }
            if mode == .off { background = false }   // did not open
            // Turning the microphone on is the owner's «I am here»: a waiting summary is offered now.
            if mode != .off { summary.noteWake() }
        } else if mode == .background {
            stop(send: false)
        }
    }

    /// At launch: recording starts if it was on.
    func startRecordingIfOn() async {
        guard background, mode == .off else { return }
        await listen(.background)
        if mode == .off { background = false }
    }

    func listen(_ mode: Mode = .direct) async {
        problem = nil
        guard let ears else { problem = EarsError.notBuilt.localizedDescription; return }
        guard await Self.microphonePermitted() else {
            problem = "Нет доступа к микрофону: Системные настройки → Конфиденциальность → Микрофон → Вера."
            return
        }
        let engine = self.engine
        // The echo canceller's live numbers (levels, delay — no sound) beside the ears' journal.
        EchoCanceller.journal = chat.board.runtime.dataRoot.appending(path: "ears/echo.jsonl")
        do {
            let opened = try await Task.detached { [weak self] in
                try ears.start(engine: engine, voiceProcessing: false,
                               onEvent: { e in Task { @MainActor in self?.heard(e) } },
                               onLevel: { l, peaks, cols in Task { @MainActor in self?.heardLevel(l, peaks, cols) } })
            }.value
            echoCancelling = opened.echoCancelling
            loadMs = opened.loadMs
            partial = ""
            self.mode = mode
        } catch {
            problem = "Уши не открылись: \(error.localizedDescription)"
        }
    }

    /// Ends the conversation; with `send`, a phrase in progress is finished and sent.
    func stop(send: Bool) {
        guard listening else { return }
        mode = .off
        level = 0
        ears?.stop(finish: send)
        if !send { partial = ""; hearing = false }
    }

    /// `--snapshot-flows` only: a few seconds of sound to see the waves drawn.
    func drawingSample(now: Double) {
        micTrace = (0..<200).map { i in
            let speech = (60..<150).contains(i)
            return MicPoint(t: now - 4 + Double(i) * 0.02, v: Float(speech ? 0.06 + 0.1 * abs(sin(Double(i) * 0.7)) : 0.004), speech: speech)
        }
        specTrace = (0..<200).map { i in
            let speech = (60..<150).contains(i)
            return SpecColumn(t: now - 4 + Double(i) * 0.02, bands: (0..<Spectrum.bands).map { b in
                speech ? Float(-28 - Double(b) * 0.7 + 14 * sin(Double(b) * 0.9 + Double(i) * 0.3)) : -90 })
        }
        mouthTrace = [MouthClip(start: now - 2, peaks: (0..<150).map { Float(0.2 + 0.4 * abs(sin(Double($0) * 0.3))) }, seconds: 3)]
        liveTick &+= 1; mouthTick &+= 1
    }

    private func heardLevel(_ rms: Float, _ peaks: [Float], _ columns: [[Float]]) {
        level = rms
        if hearing, overHer, !interruptedHer, speaking { judgeBargeIn(rms) }
        let now = Date().timeIntervalSince1970
        let step = 0.02
        for (i, p) in peaks.enumerated() {
            micTrace.append(MicPoint(t: now - Double(peaks.count - 1 - i) * step, v: p, speech: hearing))
        }
        if micTrace.count > 400 { micTrace.removeFirst(micTrace.count - 400) }
        for (i, c) in columns.enumerated() {
            specTrace.append(SpecColumn(t: now - Double(columns.count - 1 - i) * step, bands: c))
        }
        if specTrace.count > 300 { specTrace.removeFirst(specTrace.count - 300) }
        liveTick &+= 1
    }

    private func heard(_ e: HearingEvent) {
        switch e {
        case .started:
            hearing = true
            partial = ""
            phraseStarted = Date()
            wokeInPhrase = false
            partialCount = 0
            firstPartialMs = nil
            chat.board.noteFlow(.micToGate)
            chat.board.noteFlow(.gateToEars)
            // Barge-in: talking over Vera stops her voice and the turn she is speaking for. The microphone stays open
            // while she speaks — her own voice is taken out of it (VeraEars, EchoCanceller) — and a voice over the
            // threshold («порог» on the microphone) interrupts her: what is left of hers is quieter, and so is the
            // television.
            overHer = speaking
            interruptedHer = false
            bargeLevels = speaking ? [(Date(), level)] : []
        case .judged(let p, let finished):
            lastTurn = (p, finished)
            turnHistory.append(p)
            if turnHistory.count > 8 { turnHistory.removeFirst(turnHistory.count - 8) }
            holding = !finished
            chat.board.noteFlow(.turnJudge)
            if finished { chat.board.noteFlow(.judgeToEars, at: Date().addingTimeInterval(FlowMonitor.flight * 0.6)) }
        case .partial(let text):
            partial = text
            partialCount += 1
            if firstPartialMs == nil, let t0 = phraseStarted { firstPartialMs = Int(Date().timeIntervalSince(t0) * 1000) }
            chat.board.noteFlow(.micToEars)
            // The key phrase in the words so far: awake at once — no waiting for the pause after the phrase; what is
            // said on goes as the request when the phrase ends.
            if mode == .background, !wokeInPhrase, WakePhrase.match(text) != nil {
                wokeInPhrase = true
                wakes += 1
                summary.noteWake()
                activate(woke: true)
                Self.chime()
            }
        case .dropped(let text, let seconds):
            setAside(text, seconds: seconds, db: Loudness.decibels(level))
        case .final(let text, let seconds, let ms, let loudness):
            hearing = false
            holding = false
            partial = ""
            lastTiming = (seconds, ms)
            lastLoudness = loudness
            phrases += 1
            chat.board.noteFlow(.gateToEars)
            chat.board.noteFlow(.earsMerge)
            let wokeEarly = wokeInPhrase
            wokeInPhrase = false
            // Began over her and did not interrupt her: her own voice, left after the canceller — not a phrase.
            if overHer && !interruptedHer {
                setAside(text, seconds: seconds, db: loudness.db)
                return
            }
            overHer = false
            let inBackground = mode == .background || wokeEarly
            // The key word alone decides (no loudness gate: a short «Вера» is mostly silence, its median level is low).
            let request = inBackground ? WakePhrase.match(text) : nil
            // «Вера, стоп / играй / дальше / громче…» — the music's quick commands (the phone's table), done right here
            // in any mode: no Hermes, the agent has no hands on the Mac's player.
            let quick = wokeEarly ? nil : Self.musicCommand(text)
            // «Вера, звук тише / погаси экран / открой телеграм…» — the Mac's own settings (`MacAction`), any mode.
            let mac = wokeEarly || quick != nil ? nil : MacAction.parse(text)
            // «Усыпить Мак?» is open: «да» / «нет» answers it, whatever the mode.
            // «Вера, дай сводку» — the summary on demand, any mode.
            let wantsSummary = wokeEarly || quick != nil || mac != nil ? false : SummaryRequest.parse(text)
            let sleepAnswer = sleepAsked.map { Date().timeIntervalSince($0) < 15 } == true ? VoiceApproval.parse(text) : nil
            let goes = quick == nil && mac == nil && !wantsSummary && sleepAnswer == nil && !text.isEmpty && (!inBackground || request?.isEmpty == false)
            var entry = EarsJournal.Phrase(ts: Date().timeIntervalSince1970, engine: engine.rawValue, seconds: seconds,
                                           firstPartialMs: firstPartialMs, decodeMs: ms, chars: text.count, partials: partialCount)
            entry.db = (loudness.db * 10).rounded() / 10
            entry.sent = goes
            journal.append(entry)
            refreshComparison()
            if goes {
                let end = Date().timeIntervalSince1970 - Double(ms) / 1000
                chat.board.pulse.turns.phrase(start: end - seconds, end: end, decodeMs: ms)
            }
            if background, !text.isEmpty {
                backgroundLog.append(.init(ts: Date().timeIntervalSince1970, text: text, seconds: seconds,
                                           db: (loudness.db * 10).rounded() / 10, woke: request != nil))
                lastBackground = (text, loudness.db); backgroundCount += 1
            }
            if let sleepAnswer {
                lastHeard = text
                sleepAsked = nil
                if sleepAnswer == .once { runMac(.action(.sleep), confirmed: true) } else { say("Не усыпляю.") }
            } else if wantsSummary {
                lastHeard = text
                summaryAsks += 1
                summary.onDemand()
            } else if let mac {
                lastHeard = text
                if !inBackground { lastActivity = Date() }
                runMac(mac)
            } else if let quick {
                lastHeard = text
                if !inBackground { lastActivity = Date() }
                runMusic(quick)
            } else if wokeEarly {
                lastActivity = Date()
                if let request, !request.isEmpty { deliver(request) }
            } else if inBackground {
                // «Рассказать?» is open: only «да» / «потом» is taken, Vera stays inactive; anything else stays in
                // the background, as always.
                if let request { wake(request) } else if summary.answerHeard(text) { lastHeard = text }
            } else {
                lastActivity = Date()
                deliver(text)
            }
        }
    }

    /// A phrase over Vera's voice, taken as what is left of it: not sent, but kept in the recording.
    private func setAside(_ text: String, seconds: Double, db: Double) {
        overHer = false
        hearing = false; holding = false; partial = ""
        guard background, !text.isEmpty else { return }
        backgroundLog.append(.init(ts: Date().timeIntervalSince1970, text: text, seconds: seconds,
                                   db: (db * 10).rounded() / 10, woke: false, overVera: true))
    }

    /// She fell silent with a phrase still open that began over her. Her voice is gone from the microphone within
    /// `echoTail`; a phrase that outlives it is the owner's (2026-12-04: a minute-long request begun on her «Слушаю.»
    /// was dropped whole as her echo), so the ears begin it anew from where her voice ended.
    private static let echoTail = 0.2, judgeAfter = 0.6
    private func releasePhrase() {
        guard hearing, overHer, !interruptedHer else { return }
        let phrase = phraseStarted
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.judgeAfter))
            guard let self, self.hearing, self.overHer, !self.interruptedHer, !self.speaking, self.phraseStarted == phrase else { return }
            self.ears?.restart(keep: Self.judgeAfter - Self.echoTail)
        }
    }

    private func deliver(_ text: String) {
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty else { return }
        lastHeard = said
        // «Рассказать?» is open: «да» / «потом» answers it; anything else goes on to the agent.
        if summary.answer(said) { return }
        // A short «да» / «нет» answers the agent's open approval question instead of becoming a message.
        if let approval = chat.transcript.pending.first(where: { $0.method == "approval" }),
           let answer = VoiceApproval.parse(said) {
            Task { await chat.answer(approval, result: .object(["choice": .string(answer == .once ? "once" : "deny")])) }
            say(answer == .once ? "Разрешила." : "Запретила.")
            return
        }
        Task { await chat.sendText(said, display: "🎙 " + said, spoken: true) }
    }

    /// The key word while inactive: Vera becomes active; the rest of the phrase goes to the agent, or a short chime
    /// says she listens (not «Слушаю.»: a word takes a second, and the next words would land on it).
    private func wake(_ request: String) {
        wakes += 1
        summary.noteWake()
        activate(woke: true)
        if request.isEmpty { Self.chime() } else { deliver(request) }
    }

    /// The phrase is one of the music's quick commands, said to Vera by name («Вера, пауза»): the whole rest must be
    /// a command of the shared table (`QuickCommand`), so talk that merely mentions her stays what it is.
    static func musicCommand(_ text: String) -> QuickCommand? {
        guard case .command(let c) = QuickCommand.parse(text), c.isMusic else { return nil }
        return c
    }

    /// Today's quick commands done on the Mac, by command (for «Команды MacBook»).
    private(set) var quickCounts: [QuickCommand: Int] = [:]

    /// A music command: done on Vera's player, answered with a short sound (the music is not talked over).
    private func runMusic(_ c: QuickCommand) {
        // Vera's player silent: the same words go to the whole Mac — the media keys (YouTube, Spotify…) and its sound.
        if !music.playing {
            let mac: MacAction? = switch c {
            case .pause: .playPause
            case .next: .next
            case .previous: .previous
            case .louder: .volumeUp
            case .quieter: .volumeDown
            default: nil
            }
            if let mac { quickCounts[c, default: 0] += 1; runMac(.action(mac)); return }
        }
        switch c {
        case .pause: music.pause()
        case .resume: music.resume()
        case .next: music.next()
        case .previous: music.previous()
        case .louder: music.louder()
        case .quieter: music.quieter()
        default: return
        }
        quickCounts[c, default: 0] += 1
        Self.chime()
    }

    /// «Усыпить Мак?» asked (sleep is asked again first: a misheard word must not put the Mac to sleep).
    @ObservationIgnored private var sleepAsked: Date?
    /// Today's Mac commands done, by action (for «Команды MacBook»).
    private(set) var macCounts: [MacAction: Int] = [:]
    /// «Вера, дай сводку» today — the board's count.
    private(set) var summaryAsks = 0

    /// A Mac command: done off the main thread (a shortcut or an app takes a moment); the answer — a short sound, or
    /// words when it is something to hear (the time, the battery) or it did not work.
    private func runMac(_ p: MacAction.Parsed, confirmed: Bool = false) {
        let action: MacAction, app: String?
        switch p {
        case .action(let a): action = a; app = nil
        case .open(let name): action = .open; app = name
        }
        if action == .sleep && !confirmed {
            sleepAsked = Date()
            say("Усыпить Мак? Скажи «да».")
            return
        }
        macCounts[action, default: 0] += 1
        Task {
            let out = await Task.detached(priority: .userInitiated) { MacControl.run(action, app: app) }.value
            if out.spoken || !out.ok { self.say(out.text) } else { Self.chime() }
        }
    }

    /// «Я слушаю» without words: the system's short sound.
    static func chime() { NSSound(named: "Tink")?.play() }

    /// Vera active, and back to inactive after `wakeIdle` seconds of nothing (nothing said, heard, spoken or running).
    private func activate(woke: Bool) {
        self.woke = woke
        mode = .direct
        lastActivity = Date()
        idleWatch?.cancel()
        idleWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.mode == .direct else { return }
                if self.speaking || self.hearing || self.chat.transcript.running { self.lastActivity = Date(); continue }
                if Date().timeIntervalSince(self.lastActivity) >= Self.wakeIdle {
                    self.woke = false
                    if self.background { self.mode = .background } else { self.stop(send: false) }
                    return
                }
            }
        }
    }


    // MARK: Speaking

    @ObservationIgnored private var compactionSaid = Date.distantPast

    private func assistant(_ e: ChatModel.AssistantEvent) {
        let now = Date().timeIntervalSince1970
        switch e {
        case .start: chat.board.pulse.turns.messageStarted(at: now)
        case .delta: chat.board.pulse.turns.messageStarted(at: now)
        case .complete, .interim, .compacting: break
        }
        defer { if case .complete = e { chat.board.pulse.turns.messageCompleted(at: now, voicePending: speaking) } }
        guard speakReplies else { return }
        if case .compacting = e {
            // Mechanics, not a decision: the history is being squeezed and the answer will wait — said once a minute,
            // only while Vera is active (the owner is talking with her and would otherwise hear silence).
            if mode == .direct, Date().timeIntervalSince(compactionSaid) > 60 {
                compactionSaid = Date()
                say("Секунду — сжимаю память разговора, это около минуты.")
            }
            return
        }
        let id = currentReplyId
        switch e {
        case .start:
            chunker.reset()
            spoken.reset()
            replyOpen = true
            spokeThisReply = false
        case .delta(let t):
            replyOpen = true
            let part = spoken.add(t)
            // The text goes with the voice only when the voice says all of it; a spoken line in <say> leaves the
            // written answer on the screen at once.
            if spoken.mode == .plain, mouth != nil, let id, revealed[id] == nil { revealed[id] = "" }
            let parts = chunker.add(part)
            if !parts.isEmpty { spokeThisReply = true }
            parts.forEach { say($0, reply: id) }
        case .interim(let text):
            // «Проверяю погоду…» — the agent's word in the middle of the turn, spoken as it comes.
            let said = SpeechChunker.speakable(SpokenReply.spoken(text), keepStress: true)
            if !said.isEmpty { say(said) }
        case .compacting: break
        case .complete:
            let rest = spoken.finish()
            let parts = chunker.add(rest) + chunker.flush()
            if !parts.isEmpty { spokeThisReply = true }
            parts.forEach { say($0, reply: id) }
            replyOpen = false
            if !speaking { revealed.removeAll() }
            // A reply of only code, paths or links has nothing to read aloud — say so instead of silent nothing.
            if !spokeThisReply { lastSpoken = "— нечего озвучить: в ответе только код или ссылки" }
        }
    }

    private func question(_ r: ChatTranscript.PendingRequest) {
        guard speakReplies else { return }
        if r.method == "approval" {
            let what = r.description ?? r.command ?? "действие"
            say("Агент просит разрешения: \(SpeechChunker.speakable(what)). Скажи «да» или «нет».")
        } else if let q = r.questions.first {
            say("Агент уточняет: \(SpeechChunker.speakable(q.question))")
        }
    }

    private var currentReplyId: Int? {
        chat.transcript.items.last(where: { if case .assistant = $0.kind { return true }; return false })?.id
    }

    /// Barge-in: talking over Vera stops her voice and the turn she is speaking for. The microphone stays open while she
    /// speaks — her own voice is taken out of it (VeraEars, EchoCanceller) — and a voice whose median level over the last
    /// `bargeWindow` is over the threshold («порог» on the microphone) interrupts her: what is left of hers is quieter
    /// (a burst at the start of her speech, while the canceller settles, is short), and so is the television.
    private func judgeBargeIn(_ rms: Float) {
        let now = Date()
        // Her voice in the microphone is louder than the owner's until the canceller settles on it: no deciding by
        // level before that (⌘L and the button stop her any time). Without the echo reference (the system voice)
        // there is nothing to wait for.
        if mouth != nil, !EchoCanceller.settled { bargeLevels.removeAll(); return }
        bargeLevels.append((now, rms))
        guard let first = bargeLevels.first, now.timeIntervalSince(first.t) >= Self.bargeWindow - 0.05 else { return }
        bargeLevels.removeAll { now.timeIntervalSince($0.t) > Self.bargeWindow }
        let sorted = bargeLevels.map(\.rms).sorted()
        guard Loudness.decibels(sorted[sorted.count / 2]) >= thresholdDB else { return }
        interruptedHer = true
        interruptions += 1
        chat.board.pulse.turns.abort(at: now.timeIntervalSince1970)
        stopSpeaking()
        if chat.transcript.running { Task { await chat.interrupt() } }
    }

    /// Waits until she is quiet; true — what she was saying was said to the end, not cut.
    func spokeThrough() async -> Bool {
        let before = stops
        while speaking { try? await Task.sleep(for: .milliseconds(200)) }
        return stops == before
    }

    /// `reply`: the transcript item this sentence belongs to (its text is shown as it is spoken).
    func say(_ text: String, reply: Int? = nil) {
        chat.board.noteFlow(.adapterToVoice)
        lastSpoken = text
        speaking = true
        if let mouth { mouth.say(text, voice: SpeechText.forVoice(text), tag: reply ?? -1); return }
        let utterance = AVSpeechUtterance(string: SpeechText.forVoice(text))
        utterance.voice = AVSpeechSynthesisVoice(language: "ru-RU")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        synth.speak(utterance)
    }

    private func sentenceStarted(_ s: Mouth.Sentence) {
        let now = Date().timeIntervalSince1970
        mouthTrace.append(MouthClip(start: now, peaks: s.peaks, seconds: s.seconds))
        mouthTrace.removeAll { now - ($0.start + $0.seconds) > 6 }
        mouthTick &+= 1
        chat.board.pulse.turns.voiceStarted(at: now)
        guard s.tag >= 0, revealed[s.tag] != nil else { return }
        revealed[s.tag] = (revealed[s.tag]!.isEmpty ? "" : revealed[s.tag]! + " ") + s.text
    }

    func stopSpeaking() {
        if speaking { stops += 1 }
        mouth?.stop()
        synth.stopSpeaking(at: .immediate)
        chunker.reset()
        speaking = false
        releasePhrase()
        revealed.removeAll()
    }

    private func speechFinished() {
        guard mouth != nil || !synth.isSpeaking else { return }
        speaking = false
        releasePhrase()
        if !replyOpen { revealed.removeAll() }
        chat.board.pulse.turns.voiceIdle(at: Date().timeIntervalSince1970)
    }

    // MARK: Permissions

    /// The system answers on its own queue, so nothing here may be bound to the main actor.
    nonisolated static func microphonePermitted() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }
}

private final class SynthDelegate: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    var onIdle: (@Sendable () -> Void)?
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { onIdle?() }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { onIdle?() }
}
