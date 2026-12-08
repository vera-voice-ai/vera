import AVFoundation
import HermesBridge
import Foundation
import VeraEars
import SileroVoice

/// `Vera --hear <file.wav>`: the ears on a recording, fed in 100 ms chunks like the microphone does.
/// Prints each partial with the moment it appeared, each final phrase and the decode time — to compare engines.
enum HearCheck {
    static func run(file: URL, engines: [EarsEngine]) -> Int32 {
        guard let runtime = EarsRuntime.resolve() else { print("ушей нет: scripts/build-ears.sh"); return 1 }
        let samples: [Float]
        do { samples = try AudioInput.readFile(file) } catch { print("файл не читается: \(error)"); return 1 }
        print("файл \(file.lastPathComponent): \(String(format: "%.1f", Double(samples.count) / 16_000)) с · sherpa-onnx \(runtime.version ?? "?")")
        var rigs: [(engine: EarsEngine, listener: Listener)] = []
        var all: [(EarsEngine, HearingEvent, Double)] = []
        var fed = 0
        for engine in engines {
            do {
                let t0 = Date()
                let recognizer = try Recognizers.make(engine, runtime: runtime)
                let judge = SmartTurn(ears: runtime)
                let gate = try SileroGate(runtime: runtime, minSilence: judge == nil ? EarsTuning.silenceWithoutTurn : EarsTuning.silenceWithTurn)
                print("\n— \(engine.title) · загрузка \(Int(Date().timeIntervalSince(t0) * 1000)) мс")
                let eng = engine
                let l = Listener(gate: gate, recognizer: recognizer, judge: judge) { e in
                    all.append((eng, e, Double(fed) / 16_000))
                }
                rigs.append((engine: eng, listener: l))
            } catch {
                print("\(engine.title): \(error.localizedDescription)")
            }
        }
        guard !rigs.isEmpty else { return 1 }
        // One pass, same chunks to every engine: an honest A/B on identical audio.
        let started = Date()
        var i = 0
        while i < samples.count {
            let chunk = Array(samples[i..<min(i + 1600, samples.count)])
            fed += chunk.count
            for r in rigs { r.listener.feed(chunk) }
            i += 1600
        }
        // Silence after the recording, as a speaker who stopped talking.
        for r in rigs { r.listener.feed([Float](repeating: 0, count: 16_000)); r.listener.flush() }
        for (eng, e, at) in all {
            let t = String(format: "%5.2f", at)
            let tag = eng.title
            switch e {
            case .started: print("  [\(t) с] [\(tag)] голос")
            case .partial(let text): print("  [\(t) с] [\(tag)] … \(text)")
            case .judged(let p, let done): print("  [\(t) с] [\(tag)] Smart Turn \(String(format: "%.2f", p)) → \(done ? "конец фразы" : "жду продолжения")")
            case .dropped(let text, _): print("  [\(t) с] [\(tag)] ✗ \(text)")
            case .final(let text, let sec, let ms, let loud): print("  [\(t) с] [\(tag)] ✓ \(text)  (фраза \(String(format: "%.1f", sec)) с, дочитала за \(ms) мс, \(String(format: "%.0f", loud.db)) дБ)")
            }
        }
        for r in rigs {
            let finals = all.compactMap { (eng, e, _) -> Int? in
                guard eng == r.engine else { return nil }
                if case .final(_, _, let ms, _) = e { return ms } else { return nil }
            }
            let avg = finals.isEmpty ? 0 : finals.reduce(0, +) / finals.count
            print("  [\(r.engine.title)] фраз: \(finals.count), средний дочит: \(avg) мс")
        }
        let total = Date().timeIntervalSince(started)
        print("  всего: \(String(format: "%.2f", total)) с на \(String(format: "%.1f", Double(samples.count) / 16_000)) с звука")
        return 0
    }
}

/// `Vera --mic-check [seconds] [--music <file>]`: the real microphone through the ears; prints the level and what was
/// heard. A plain input, as Vera opens it (no system voice processing). With `--music` a track plays aloud the way Vera's
/// player plays it (its mixer feeds the echo reference) — what the ears still hear of it, and how far it was taken down.
enum MicCheck {
    static func run(seconds: Double, music: URL? = nil, voice: String? = nil) -> Int32 {
        guard let runtime = EarsRuntime.resolve() else { print("ушей нет"); return 1 }
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        if let music {
            do {
                let file = try AVAudioFile(forReading: music)
                engine.attach(player)
                engine.connect(player, to: engine.mainMixerNode, format: file.processingFormat)
                engine.mainMixerNode.installTap(onBus: 0, bufferSize: 2048, format: nil) { b, when in EchoReference.shared.write(b, at: when) }
                try engine.start()
                player.scheduleFile(file, at: nil)
                player.play()
                print("играет: \(music.lastPathComponent)")
            } catch { print("музыка не играет: \(error.localizedDescription)"); return 1 }
        }
        let session = EarsSession(runtime: runtime)
        nonisolated(unsafe) var peak: Float = 0
        nonisolated(unsafe) var chunks = 0
        nonisolated(unsafe) var levels: [(Date, Float)] = []
        do {
            let opened = try session.start(engine: .gigaam, voiceProcessing: false, onEvent: { e in print("  \(e)") },
                                           onLevel: { l, _, _ in chunks += 1; peak = max(peak, l); levels.append((Date(), l)) })
            print("микрофон открыт (обычный вход) · подавление эха: \(opened.echoCancelling) · загрузка \(opened.loadMs) мс")
        } catch { print("не открылся: \(error.localizedDescription)"); return 1 }
        // With `--voice`: Vera's own voice aloud, as she speaks (her mixer feeds the echo reference) — what of it is left
        // after the canceller, as the barge-in sees it: the median level of every 0.4 s.
        var mouth: Mouth?
        var spoke: Date?
        if let voice, let rt = MouthRuntime.resolve() {
            Thread.sleep(forTimeInterval: 1)
            let m = Mouth(runtime: rt); mouth = m
            spoke = Date()
            var chunker = SpeechChunker()
            // «первое | второе»: the second after a pause longer than the canceller's 3 s — her voice starting anew.
            for (i, part) in voice.components(separatedBy: " | ").enumerated() {
                if i > 0 {
                    while !EchoCanceller.live.active { Thread.sleep(forTimeInterval: 0.2) }
                    while EchoCanceller.live.active { Thread.sleep(forTimeInterval: 0.2) }
                    Thread.sleep(forTimeInterval: 1)
                    print(String(format: "заговорила снова через %.1f с от начала", Date().timeIntervalSince(spoke!)))
                }
                (chunker.add(part) + chunker.flush()).forEach { m.say($0, voice: SpeechText.forVoice($0)) }
            }
        }
        Thread.sleep(forTimeInterval: seconds)
        session.stop(finish: true)
        mouth?.stop()
        if let spoke {
            let all = levels
            var t = spoke
            var line = "медиана 0,4 с (дБ) от начала её речи:"
            while t < all.last?.0 ?? spoke {
                let w = all.filter { $0.0 > t.addingTimeInterval(-0.4) && $0.0 <= t }.map(\.1).sorted()
                if !w.isEmpty { line += String(format: " %.0f", Loudness.decibels(w[w.count / 2])) }
                t = t.addingTimeInterval(0.2)
            }
            print(line)
            print(String(format: "пик куска: %.0f дБ", Loudness.decibels(peak)))
        }
        player.stop(); engine.stop()
        print("кусков \(chunks) · пик уровня \(peak)")
        let st = EchoCanceller.stats
        if st.frames > 0 {
            print(String(format: "эхо музыки: %.1f с с музыкой · слышно %.1f дБ → осталось %.1f дБ · убрано %.1f дБ",
                         Double(st.frames) / 100, 10 * log10(st.heard / Double(st.frames * 160) + 1e-12),
                         10 * log10(st.left / Double(st.frames * 160) + 1e-12), 10 * log10((st.heard + 1e-12) / (st.left + 1e-12))))
        }
        return 0
    }
}

/// `Vera --mouth-check "<text>"`: Silero from the box speaks the text aloud, sentence by sentence; prints the timings.
enum MouthCheck {
    static func run(text: String) -> Int32 {
        guard let rt = MouthRuntime.resolve() else { print("голоса нет: scripts/build-mouth-ios.sh"); return 1 }
        let mouth = Mouth(runtime: rt)
        let done = DispatchSemaphore(value: 0)
        let t0 = Date()
        mouth.onSentence = { s in print(String(format: "[%5.2f с] звучит: %@", Date().timeIntervalSince(t0), s.text)) }
        mouth.onError = { e in print("ошибка: \(e)") }
        mouth.onIdle = { done.signal() }
        var chunker = SpeechChunker()
        let sentences = chunker.add(text) + chunker.flush()
        print("предложений: \(sentences.count)")
        sentences.forEach { print("  → \(SpeechText.forVoice($0))"); mouth.say($0, voice: SpeechText.forVoice($0)) }
        _ = done.wait(timeout: .now() + 120)
        print(String(format: "всё: %.2f с · %@ · %@", Date().timeIntervalSince(t0), rt.modelName, rt.speaker))
        return 0
    }
}
