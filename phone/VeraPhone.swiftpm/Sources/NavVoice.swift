import AVFoundation
import Foundation
import GoogleNavigation
import SileroVoice

/// Turn-by-turn prompts in Vera's voice. Google gives each step's manoeuvre and the distance to it; the phrase is made
/// here in Russian from the manoeuvre (not Google's text: street names in Thai or Latin letters Silero cannot read).
/// Plain mechanics, no model: a heads-up about 30 s before the step (when it is far enough), the command itself
/// a few seconds before it, «Перестраиваю маршрут» on a reroute, «Приехали» at the end.
/// The owner can return Google's own voice in Settings → «Карта Google».
@MainActor
final class NavVoice {
    /// `vera.nav.voice`: "vera" (default) or "google".
    static var useVera: Bool { (UserDefaults.standard.string(forKey: "vera.nav.voice") ?? "vera") == "vera" }

    /// Speaks a prompt: Vera's mouth when the microphone is on (the echo is handled there), else its own speaker.
    var speak: (String) -> Void = { NavSpeaker.shared.say($0) }

    private var step = -1
    private var early = false
    private var warned = false
    private var commanded = false
    private var rerouting = false
    private var started = false
    private var updates = 0
    private var loggedAt = Date.distantPast
    /// What the voice did, for the day's journal (`Documents/Sensors/<day>/nav.jsonl`, copied to the Mac at home).
    private let log = DayLog(name: "nav.jsonl")

    func reset() { step = -1; early = false; warned = false; commanded = false; rerouting = false; started = false; updates = 0 }

    private func say(_ text: String, _ why: String) {
        log.write(["ev": "say", "text": text, "why": why])
        speak(text)
    }

    /// Google's cadence, in Vera's voice: on a new long step «Продолжайте движение N»; about a kilometre before the
    /// manoeuvre «Через километр …»; ~30 s before «Через N метров …»; at the manoeuvre the command itself (with
    /// «затем …» when the next one follows right after). The words are Google's own instruction (Russian — the app
    /// speaks Russian), with the street names in Thai or Latin letters left out; the manoeuvre's own phrase when
    /// nothing Russian is left.
    func update(_ info: GMSNavigationNavInfo) {
        updates += 1
        let s = info.currentStep
        if Date().timeIntervalSince(loggedAt) > 15 {
            loggedAt = Date()
            log.write(["ev": "info", "n": updates, "state": info.navState.rawValue, "step": s?.stepNumber ?? -1,
                       "maneuver": s.map { Int($0.maneuver.rawValue) } ?? -1, "m": Self.whole(info.distanceToCurrentStepMeters),
                       "s": Self.whole(info.timeToCurrentStepSeconds), "rest": info.remainingSteps.count, "vera": Self.useVera,
                       "google": s?.fullInstructionText ?? ""])
        }
        guard Self.useVera else { return }
        if info.navState == .rerouting {
            if !rerouting { rerouting = true; say("Перестраиваю маршрут.", "reroute") }
            return
        }
        rerouting = false
        guard info.navState == .enroute, let s else { return }
        // Google sends NaN / infinity while it does not know yet (right after «Поехали»): Int(NaN) traps.
        guard info.distanceToCurrentStepMeters.isFinite else { return }
        let meters = info.distanceToCurrentStepMeters
        let seconds = info.timeToCurrentStepSeconds.isFinite ? info.timeToCurrentStepSeconds : .greatestFiniteMagnitude
        let newStep = s.stepNumber != step
        if newStep { step = s.stepNumber; early = false; warned = false; commanded = false }
        guard let text = Self.words(s) else { return }
        if !started || newStep {
            let first = !started
            started = true
            if first || meters >= 1500 {
                // The start, or a long stretch after a manoeuvre: what comes next and how far.
                var line = first ? "Поехали. " : ""
                if meters >= 1500 { line += "Продолжайте движение \(Self.distance(meters)). Затем \(Self.lower(text))." ; early = true }
                else if meters >= 120 { line += "Через \(Self.distance(meters)) \(Self.lower(text))."; early = true; warned = true }
                else { line += text + "." ; early = true; warned = true; commanded = true }
                say(line, first ? "start" : "continue")
                return
            }
        }
        if !commanded, seconds <= 8 || meters <= 40 {
            commanded = true; warned = true; early = true
            var line = text + "."
            if let next = info.remainingSteps.first, next.distanceFromPrevStepMeters < 150, let then = Self.words(next) {
                line += " Затем \(Self.lower(then))."
            }
            say(line, "now")
        } else if !warned, seconds <= 35, meters >= 120 {
            warned = true; early = true
            say("Через \(Self.distance(meters)) \(Self.lower(text)).", "ahead")
        } else if !early, meters <= 1100, meters >= 700, seconds > 40 {
            early = true
            say("Через \(Self.distance(meters)) \(Self.lower(text)).", "early")
        }
    }

    /// What to say for a step: Google's Russian instruction without non-Russian names; else — Google speaks English
    /// (street names in English) — the manoeuvre's own Russian command with the road's name after it («Поверните
    /// налево на Sukhumvit Road»; the name goes to the iPhone's English voice).
    static func words(_ s: GMSNavigationStepInfo) -> String? {
        if let g = russian(s.fullInstructionText) { return g }
        let m = Int(s.maneuver.rawValue)
        let name = s.simpleRoadName.trimmingCharacters(in: .whitespaces)
        guard let cmd = phrase(m, exit: s.roundaboutTurnNumber) else {
            // Depart or a road changing its name: just where to go on.
            return name.isEmpty ? nil : "Дальше по \(name)"
        }
        guard !name.isEmpty, ![2, 3, 4].contains(m) else { return cmd }
        return "\(cmd) на \(name)"
    }

    /// Keeps the Russian words (and numbers) of Google's instruction, and the place names (Thai, Latin) the phone has a
    /// voice for — they are said in that voice. A name with no voice is dropped with the prepositions it leaves hanging
    /// and the numbers that belonged to it («ซอย 10» — not a lone «10»). Nil when it is not Russian at all.
    static func russian(_ text: String) -> String? {
        let cyr = CharacterSet(charactersIn: "абвгдеёжзийклмнопрстуфхцчшщъыьэюяАБВГДЕЁЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯ")
        let lines = text.components(separatedBy: .newlines).joined(separator: " ")
        var words: [String] = []
        var dropping = false
        for raw in lines.split(separator: " ") {
            let w = String(raw)
            let letters = w.unicodeScalars.filter { CharacterSet.letters.contains($0) }
            if letters.isEmpty {
                if w.rangeOfCharacter(from: .decimalDigits) != nil, !dropping { words.append(w) }
                continue
            }
            if letters.allSatisfy({ cyr.contains($0) }) { words.append(w); dropping = false; continue }
            if let l = Mouth.language(of: raw), Mouth.voice(for: l) != nil { words.append(w); dropping = false; continue }
            words.append("|"); dropping = true
        }
        // A dropped name cuts the sentence: «на», «по», «в сторону» before it go too.
        let hanging: Set<String> = ["на", "по", "в", "во", "к", "ко", "с", "со", "до", "через", "сторону", "направлении", "улицу", "улице", "шоссе", "дорогу", "дороге", "и", "/", "-", "—"]
        var out: [String] = []
        for w in words {
            if w == "|" {
                while let last = out.last, hanging.contains(last.lowercased().trimmingCharacters(in: .punctuationCharacters)) { out.removeLast() }
                continue
            }
            out.append(w)
        }
        while let last = out.last, hanging.contains(last.lowercased().trimmingCharacters(in: .punctuationCharacters)) { out.removeLast() }
        let joined = out.joined(separator: " ").trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
        guard joined.unicodeScalars.contains(where: { cyr.contains($0) }), joined.count >= 4 else { return nil }
        return joined
    }

    func arrived() { if Self.useVera { say("Приехали.", "arrived") } }

    // MARK: Words

    /// The manoeuvre as a Russian command; nil for those not worth saying (depart, name change, unknown).
    static func phrase(_ m: Int, exit: Int) -> String? {
        switch m {
        case 2: "Вы у цели"
        case 3: "Цель слева"
        case 4: "Цель справа"
        case 5: "Прямо"
        case 6: "Поверните налево"
        case 7: "Поверните направо"
        case 8, 17, 19, 24, 35: "Держитесь левее"
        case 9, 18, 20, 25, 36: "Держитесь правее"
        case 10, 26, 37: "Плавно налево"
        case 11, 27, 38: "Плавно направо"
        case 12, 28, 39: "Резко налево"
        case 13, 29, 40: "Резко направо"
        case 14, 15, 30, 31, 41, 42: "Развернитесь"
        case 16: "Перестройтесь"
        case 21: "Заезжайте на эстакаду"
        case 22: "Налево на эстакаду"
        case 23: "Направо на эстакаду"
        case 32: "Съезд"
        case 33: "Съезд налево"
        case 34: "Съезд направо"
        case 43...60: roundabout(exit)
        case 61, 62: "Съезжайте с кольца"
        case 63, 64: "Паром"
        default: nil
        }
    }

    static func roundabout(_ exit: Int) -> String {
        let n = ["", "первый", "второй", "третий", "четвёртый", "пятый", "шестой", "седьмой"]
        return exit > 0 && exit < n.count ? "На кольце \(n[exit]) съезд" : "На кольце"
    }

    static func lower(_ s: String) -> String { s.prefix(1).lowercased() + s.dropFirst() }

    /// Distance in words (Silero reads words better than digits): rounded the way a person says it.
    /// A Double as Int for the journal; -1 for NaN or infinity (Int() of those traps).
    static func whole(_ x: Double) -> Int { x.isFinite ? Int(max(-1e9, min(1e9, x))) : -1 }

    static func distance(_ m: Double) -> String {
        guard m.isFinite, m >= 0 else { return "немного" }
        if m < 1000 {
            let r = m < 300 ? (m / 50).rounded() * 50 : (m / 100).rounded() * 100
            let words = [50: "пятьдесят", 100: "сто", 150: "сто пятьдесят", 200: "двести", 250: "двести пятьдесят",
                         300: "триста", 400: "четыреста", 500: "пятьсот", 600: "шестьсот", 700: "семьсот",
                         800: "восемьсот", 900: "девятьсот"]
            if let w = words[Int(r)] { return "\(w) метров" }
            return "километр"
        }
        let km = (m / 500).rounded() / 2
        switch km {
        case ..<1.25: return "километр"
        case ..<1.75: return "полтора километра"
        case ..<2.5: return "два километра"
        case ..<3.5: return "три километра"
        case ..<4.5: return "четыре километра"
        default: return "\(Int(km.rounded())) километров"
        }
    }
}

/// Vera's voice for navigation while the microphone is off: Silero (or the system voice) into its own player, mixed
/// with the music — the music is not dimmed.
@MainActor
final class NavSpeaker {
    static let shared = NavSpeaker()
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(SileroVoice.sampleRate), channels: 1, interleaved: false)!
    private let system = AVSpeechSynthesizer()

    private init() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    /// The prompt piece by piece, in order: Russian in Vera's voice (Silero, or the chosen iOS voice), each place name
    /// in the iPhone's voice of its letters — all into one player, so nothing overlaps.
    func say(_ text: String) {
        let pieces = Mouth.pieces(text)
        Task { @MainActor in
            for p in pieces {
                if let samples = await render(p), !samples.isEmpty { play(samples) }
            }
        }
    }

    private func render(_ p: SpeechPiece) async -> [Float]? {
        if p.language == nil, Mouth.usesSilero {
            return await withCheckedContinuation { (done: CheckedContinuation<[Float]?, Never>) in
                PhoneSilero.shared.synthesize(p.text) { @Sendable result in
                    done.resume(returning: try? result.get())
                }
            }
        }
        let u = AVSpeechUtterance(string: p.text)
        u.voice = p.language.flatMap(Mouth.voice(for:)) ?? Mouth.voice
        let target = format
        return await withCheckedContinuation { (done: CheckedContinuation<[Float]?, Never>) in
            let collected = SampleBox()
            system.write(u) { @Sendable buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 { done.resume(returning: collected.samples); return }
                collected.append(NavSpeaker.floats(pcm, to: target))
            }
        }
    }

    /// The system voice's buffer as mono floats at the player's rate.
    nonisolated static func floats(_ pcm: AVAudioPCMBuffer, to f: AVAudioFormat) -> [Float] {
        guard let conv = AVAudioConverter(from: pcm.format, to: f),
              let out = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(Double(pcm.frameLength) * f.sampleRate / pcm.format.sampleRate) + 512)
        else { return [] }
        var given = false
        conv.convert(to: out, error: nil) { _, st in
            if given { st.pointee = .noDataNow; return nil }
            given = true; st.pointee = .haveData; return pcm
        }
        guard let ch = out.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength)))
    }

    private func play(_ samples: [Float]) {
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        pcm.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { pcm.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        ensureSession()
        if !engine.isRunning { do { try engine.start() } catch { NSLog("VERA-NAV голос: %@", error.localizedDescription); return } }
        player.scheduleBuffer(pcm)
        if !player.isPlaying { player.play() }
    }

    /// Plays alongside whatever the app plays: the music's session stays as it is; with nothing playing — playback,
    /// mixed with other apps.
    private func ensureSession() {
        let s = AVAudioSession.sharedInstance()
        guard s.category != .playback, s.category != .playAndRecord else { return }
        try? s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? s.setActive(true)
    }
}

/// Samples gathered from the synthesizer's thread.
final class SampleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Float] = []
    func append(_ s: [Float]) { lock.lock(); all += s; lock.unlock() }
    var samples: [Float] { lock.lock(); defer { lock.unlock() }; return all }
}
