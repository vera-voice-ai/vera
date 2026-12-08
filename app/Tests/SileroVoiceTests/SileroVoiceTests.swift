import Foundation
import Testing
@testable import SileroVoice

/// The phone's Silero (v5_6) against the original Python. `golden.json` was made by the original model
/// (scripts/build-mouth-ios.sh → export.py): text → prepared → after homographs → accented → ids, and what the
/// original fed its networks — sentence types, focus, the predictor calls apply_tts made itself.
/// The voice files come from the build (`~/.vera03/build/mouth-ios/out`, not in git); without them these tests are
/// skipped. No network, no model calls beyond local ONNX.
enum VoiceFiles {
    static var dir: URL? {
        let env = ProcessInfo.processInfo.environment["VERA_MOUTH_IOS"]
        let d = env.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".vera03/build/mouth-ios/out")
        return SileroVoice.isComplete(d) ? d : nil
    }
    /// onnxruntime from the ears' build (the same dylib the app carries).
    static var onnxruntime: URL? {
        let u = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".vera03/build/ears/lib/lib/libonnxruntime.dylib")
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }
    static let text: SileroText? = dir.flatMap { try? SileroText(dir: $0) }
    static let voice: SileroVoice? = {
        guard let d = dir, let lib = onnxruntime else { return nil }
        try? OnnxRuntime.load(dylib: lib)
        return try? SileroVoice(dir: d)
    }()

    struct Call: Decodable, Equatable { let net: String; let seq, types, focus: [Int64] }
    struct Case: Decodable {
        let text, prepared, homo, accented: String
        let ids, types, focus: [Int64]
        let durations_given, pitch_given: Bool
        let calls: [Call]
    }
    static let golden: [Case] = {
        guard let url = Bundle.module.url(forResource: "golden", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Case].self, from: data)) ?? []
    }()
}

/// Homographs answered from the golden "after homographs" text: lets the n-gram accentor and the tokenizer path be
/// checked without onnxruntime.
@Suite struct SileroTextTests {
    @Test(.enabled(if: VoiceFiles.text != nil)) func preparesLikeTheOriginal() throws {
        let t = try #require(VoiceFiles.text)
        #expect(VoiceFiles.golden.count >= 30)
        for c in VoiceFiles.golden { #expect(t.prepare(c.text) == c.prepared, "\(c.text)") }
    }

    @Test(.enabled(if: VoiceFiles.text != nil)) func accentsLikeTheOriginal() throws {
        let t = try #require(VoiceFiles.text)
        for c in VoiceFiles.golden {
            #expect(t.accentor.accent(c.homo) == c.accented, "\(c.homo)")
            #expect(t.ids(accented: c.accented) == c.ids, "\(c.accented)")
        }
    }

    @Test(.enabled(if: VoiceFiles.text != nil)) func homographWordsAndTokens() throws {
        let t = try #require(VoiceFiles.text)
        let s = Array("мой замок, а +я".unicodeScalars)
        #expect(Homographs.words(s).map { str(s[$0.start..<$0.end]) } == ["мой", "замок", "а", "+я"])
        let ids = t.homographs.tokenizer.encode("мой [HOMO] замок [/HOMO] на двери.")
        #expect(ids.first == t.homographs.tokenizer.cls && ids.last == t.homographs.tokenizer.sep)
        #expect(ids.contains(t.homographs.startId) && ids.contains(t.homographs.endId))
    }

    @Test func durationRules() {
        let raw: [Float] = [11.2, 0.1, -1, 2, 53.6, 2]
        #expect(SileroVoice.durations(raw) == [5, 0, 0, 2, 13, 2])  // first ≤ 5, last ≤ 7, one before it = 13, third from end ≤ 13
        // the first sentence emphasized: first ≤ 20, the next four ≥ 5
        #expect(SileroVoice.durations([30, 0.1, 9, 2, 1, 1, 53.6, 2], emphasis: true) == [20, 5, 9, 5, 5, 1, 13, 2])
    }

    @Test(.enabled(if: VoiceFiles.text != nil)) func phrasePatternsCompile() throws {
        let t = try #require(VoiceFiles.text)
        #expect(t.homographs.phrases.count > 1000)
        for (w, p) in t.homographs.phrases {
            let re = try NSRegularExpression(pattern: p.pattern, options: [.caseInsensitive])
            #expect(re.numberOfCaptureGroups == p.variants.count, "\(w)")
        }
        #expect(t.homographs.phraseVariant("все", mark: "Да [HOMO] все [/HOMO] в порядке, не волнуйся.") == "вс+ё")
    }

    @Test(.enabled(if: VoiceFiles.text != nil)) func sentenceTypes() throws {
        let r = try #require(VoiceFiles.text).prosody
        #expect(r.classify(text: "Кто пришёл? Чай или кофе? Ты придёшь, правда? Ты пришёл? Ура! Да.")
                == ["wh_q", "alternative_q", "tag_q", "general_q", "exclam", "st"])
        #expect(r.classify(sentence: "«Ну, и как дела?»") == "wh_q")
        #expect(r.classify(sentence: "Да?!") == "general_q")
    }
}

@Suite struct SileroVoiceTests {
    @Test(.enabled(if: VoiceFiles.voice != nil)) func homographsLikeTheOriginal() throws {
        let v = try #require(VoiceFiles.voice)
        for c in VoiceFiles.golden { #expect(try v.text.homographs.solve(c.prepared, scorer: v) == c.homo, "\(c.prepared)") }
    }

    /// Types, focus and every predictor call as the original made them — the sentence windows included.
    @Test(.enabled(if: VoiceFiles.voice != nil)) func plansLikeTheOriginal() throws {
        let v = try #require(VoiceFiles.voice)
        for c in VoiceFiles.golden {
            let plan = try #require(try v.text.plan(c.text, scorer: v), "\(c.text)")
            #expect(plan.ids == c.ids, "\(c.text)")
            #expect(plan.types == c.types, "\(c.text)")
            #expect(plan.focus == c.focus, "\(c.text)")
            let nets = RecordingNets()
            _ = try plan.prosody(nets)
            var expected = c.calls
            if !c.durations_given { expected.append(.init(net: "duration", seq: c.ids, types: c.types, focus: c.focus)) }
            if !c.pitch_given { expected.append(.init(net: "pitch", seq: c.ids, types: c.types, focus: c.focus)) }
            #expect(nets.calls == expected, "\(c.text)")
        }
    }

    @Test(.enabled(if: VoiceFiles.voice != nil)) func brokenEmphasisIsAnError() throws {
        let v = try #require(VoiceFiles.voice)
        #expect(throws: SileroError.self) { try v.text.plan("Я **завтра уезжаю.", scorer: v) }
        // the voice says such a text without marks
        #expect(try v.synthesize("Я ** завтра ** уезжаю.") == v.synthesize("Я завтра уезжаю."))
    }

    /// The whole voice against the original's audio (texts and audio written by the build script).
    @Test(.enabled(if: VoiceFiles.voice != nil)) func speaksLikeTheOriginal() throws {
        let v = try #require(VoiceFiles.voice), dir = try #require(VoiceFiles.dir)
        struct Ref: Decodable { let text, audio: String }
        let refs = try JSONDecoder().decode([Ref].self, from: Data(contentsOf: dir.appending(path: "reference.json")))
        #expect(refs.count >= 3)
        for r in refs {
            let ref = try Data(contentsOf: dir.appending(path: r.audio)).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            let audio = try v.synthesize(r.text)
            #expect(audio.count == ref.count, "\(r.text)")
            let diff = zip(audio, ref).map { abs($0 - $1) }.max() ?? 1
            #expect(diff < 2e-3, "\(r.text): max diff \(diff)")
        }
    }

    @Test(.enabled(if: VoiceFiles.voice != nil)) func emphasisIsHeard() throws {
        let v = try #require(VoiceFiles.voice)
        let plain = try v.synthesize("Я завтра уезжаю."), marked = try v.synthesize("Я **завтра** уезжаю.")
        #expect(marked.count > plain.count)
    }
}

/// Predictors that only write the calls down (zeros out: durations 0, pitch 0).
final class RecordingNets: ProsodyNets {
    var calls: [VoiceFiles.Call] = []
    func logDurations(seq: [Int64], types: [Int64], focus: [Int64]) throws -> [Float] {
        calls.append(.init(net: "duration", seq: seq, types: types, focus: focus)); return Array(repeating: 0, count: seq.count)
    }
    func pitch(seq: [Int64], types: [Int64], focus: [Int64]) throws -> [Float] {
        calls.append(.init(net: "pitch", seq: seq, types: types, focus: focus)); return Array(repeating: 0, count: seq.count)
    }
}
