import Foundation

/// Vera's voice — Silero TTS v5_6 (ru), the same model as the Mac's mouth, without Python: the text side in Swift
/// (`SileroText`, `Prosody.swift`) and five ONNX networks exported from `v5_6_ru.pt` by `scripts/build-mouth-ios.sh`:
///   silero-duration.onnx  symbol ids, sentence types, focus, speaker → log durations
///   silero-pitch.onnx     the same → pitch
///   silero-encoder.onnx   symbol ids, speaker, pitch → conditioned encoder rows
///   silero-decoder.onnx   rows repeated by duration → 48 kHz audio (decoder, mel, vocoder and ISTFT inside)
///   silero-homo.onnx      the homograph BERT
/// The export is checked against the original (tests in the build script): same audio to ~1e-4.
public final class SileroVoice: @unchecked Sendable {
    public static let sampleRate = 48_000
    public static let files = ["silero-duration.onnx", "silero-pitch.onnx", "silero-encoder.onnx", "silero-decoder.onnx",
                               "silero-homo.onnx", "silero-text.json", "silero-ngrams.txt", "silero-ngrams.bin"]

    public let text: SileroText
    private let duration: OnnxModel, pitch: OnnxModel, encoder: OnnxModel, decoder: OnnxModel, homo: OnnxModel

    /// True when `dir` has every file of the voice.
    public static func isComplete(_ dir: URL) -> Bool {
        files.allSatisfy { FileManager.default.fileExists(atPath: dir.appending(path: $0).path) }
    }

    /// onnxruntime must be ready (`OnnxRuntime.load` / `.use`). Loading takes a second or two.
    public init(dir: URL, threads: Int = 2) throws {
        text = try SileroText(dir: dir)
        func load(_ name: String) throws -> OnnxModel { try OnnxModel(url: dir.appending(path: name), threads: threads) }
        duration = try load("silero-duration.onnx")
        pitch = try load("silero-pitch.onnx")
        encoder = try load("silero-encoder.onnx")
        decoder = try load("silero-decoder.onnx")
        homo = try load("silero-homo.onnx")
    }

    /// One text (already through `SpeechText.forVoice`; «**слово**» and «*слово*» marks kept) → mono float samples at
    /// 48 kHz; empty when there is nothing to say.
    public func synthesize(_ sentence: String, speaker: String = "baya") throws -> [Float] {
        let planned: SpeechPlan?
        do { planned = try text.plan(sentence, scorer: self) } catch SileroError.markup {
            // A mark broken on the way («**5**» → «** пять **» by forVoice): said without marks, as plain text.
            planned = try text.plan(sentence.replacingOccurrences(of: "*", with: ""), scorer: self)
        }
        guard let plan = planned, plan.ids.count >= 4 else { return [] }
        let spk = Int64(text.speakers[speaker] ?? text.speakers["baya"] ?? 1)
        let (durs, pitchRow) = try plan.prosody(Nets(voice: self, speaker: spk))
        let ids = plan.ids, n = Int64(ids.count)
        let enc = try encoder.run([.int64("seq", ids, [1, n]), .int64("speaker", [spk], [1]), .float("pitch", pitchRow, [1, n])],
                                  outputs: ["cond"])
        let width = Int(enc[0].shape.last ?? 128)
        var frames: [Float] = []
        frames.reserveCapacity(durs.reduce(0, +) * width)
        for (t, d) in durs.enumerated() where d > 0 {
            let row = enc[0].data[(t * width)..<((t + 1) * width)]
            for _ in 0..<d { frames.append(contentsOf: row) }
        }
        let count = frames.count / width
        guard count >= 8 else { return [] }
        let audio = try decoder.run([.float("frames", frames, [1, Int64(count), Int64(width)])], outputs: ["audio"])
        return audio[0].data
    }

    /// The model's duration rules for plain text (`MultiTTSModel.forward`, `cap_sos`, `fx_durs`): `raw` is exp − 1 of
    /// the predicted log durations; no negatives, rounded half to even; the first symbol ≤ 5 frames (≤ 20 when the
    /// first sentence holds an emphasis, and then the next four ≥ 5), the last ≤ 7, the one before it exactly 13, the
    /// third from the end ≤ 13.
    static func durations(_ raw: [Float], emphasis: Bool = false) -> [Int] {
        var d = raw.map { max($0, 0).rounded(.toNearestOrEven) }
        let n = d.count
        guard n >= 3 else { return d.map { Int($0) } }
        d[0] = min(d[0], emphasis ? 20 : 5)
        if emphasis { for i in 1..<min(5, n - 1) { d[i] = max(d[i], 5) } }
        d[n - 1] = min(d[n - 1], 7); d[n - 2] = 13; d[n - 3] = min(d[n - 3], 13)
        return d.map { Int($0) }
    }

    /// The two predictors for one speaker.
    private struct Nets: ProsodyNets {
        let voice: SileroVoice, speaker: Int64
        func run(_ m: OnnxModel, _ out: String, _ seq: [Int64], _ types: [Int64], _ focus: [Int64]) throws -> [Float] {
            let shape = [1, Int64(seq.count)]
            return try m.run([.int64("seq", seq, shape), .int64("speaker", [speaker], [1]), .int64("types", types, shape),
                              .int64("focus", focus, shape)], outputs: [out])[0].data
        }
        func logDurations(seq: [Int64], types: [Int64], focus: [Int64]) throws -> [Float] {
            try run(voice.duration, "log_dur", seq, types, focus)
        }
        func pitch(seq: [Int64], types: [Int64], focus: [Int64]) throws -> [Float] {
            try run(voice.pitch, "pitch", seq, types, focus)
        }
    }
}

extension SileroVoice: HomographScorer {
    public func homographLogits(ids: [[Int64]], starts: [Int64], ends: [Int64]) throws -> [Float] {
        let n = ids.count, l = ids.first?.count ?? 0
        let out = try homo.run([.int64("input_ids", ids.flatMap { $0 }, [Int64(n), Int64(l)]),
                                .int64("start", starts, [Int64(n)]), .int64("end", ends, [Int64(n)])],
                               outputs: ["logit"])
        return out[0].data
    }
}
