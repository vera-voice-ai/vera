import CSherpa
import Foundation

/// A recording → phrases and words with their times, for the owner's videos (cuts and captions, plugin vera-mac).
/// The same box parts as `VoiceNote`: Silero VAD cuts the speech into phrases (here at 0.3 s of silence, so the pauses
/// between phrases can be dropped), GigaAM v4 decodes each phrase whole and gives every token its time.
public struct TimedWord: Codable, Sendable, Equatable {
    public var w: String
    public var start: Double
    public var end: Double
    public init(w: String, start: Double, end: Double) { self.w = w; self.start = start; self.end = end }
}

public struct TimedSegment: Codable, Sendable, Equatable {
    public var id: Int
    public var start: Double
    public var end: Double
    public var text: String
    public var words: [TimedWord]
    public init(id: Int, start: Double, end: Double, text: String, words: [TimedWord]) {
        self.id = id; self.start = start; self.end = end; self.text = text; self.words = words
    }
}

public struct TimedTranscript: Codable, Sendable, Equatable {
    public var duration: Double
    public var segments: [TimedSegment]
    public init(duration: Double, segments: [TimedSegment]) { self.duration = duration; self.segments = segments }

    /// One line per phrase: `id  start–end  text` — what the agent reads to choose the cuts.
    public var lines: String {
        segments.map { String(format: "%3d  %6.2f–%6.2f  ", $0.id, $0.start, $0.end) + $0.text }.joined(separator: "\n")
    }
}

public enum TimedTranscriber {
    static let rate = Listener.sampleRate

    public static func transcribe(_ samples: [Float], runtime: EarsRuntime) throws -> TimedTranscript {
        let gate = try SileroGate(runtime: runtime, minSilence: 0.3, minSpeech: 0.2, maxSpeech: 20)
        let giga = try GigaAMRecognizer(runtime: runtime, threads: 4)
        var segments: [TimedSegment] = []
        for piece in pieces(samples, gate: gate) {
            let (text, tokens) = giga.decodeTimed(piece.samples)
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            let start = Double(piece.start) / Double(rate)
            let end = start + Double(piece.samples.count) / Double(rate)
            for part in split(words(tokens, text: clean, start: start, end: end), start: start, end: end) {
                segments.append(TimedSegment(id: segments.count, start: round3(part.start), end: round3(part.end),
                                             text: part.words.map(\.w).joined(separator: " "), words: part.words))
            }
        }
        return TimedTranscript(duration: round3(Double(samples.count) / Double(rate)), segments: segments)
    }

    /// The pieces with voice and where each begins (in samples): `Listener.prerollSamples` before each, at most 20 s long.
    static func pieces(_ samples: [Float], gate: VoiceGate) -> [(start: Int, samples: [Float])] {
        let w = Listener.window, prerollLimit = Listener.prerollSamples, maxPiece = 20 * rate
        var out: [(Int, [Float])] = [], phrase: [Float] = [], preroll: [Float] = []
        var inPhrase = false, start = 0, pos = 0
        let audio = samples + [Float](repeating: 0, count: rate)
        while pos + w <= audio.count {
            let win = Array(audio[pos..<pos + w]); pos += w
            let (speaking, ended) = gate.accept(win)
            if inPhrase {
                phrase += win
                if ended || !speaking || phrase.count >= maxPiece { out.append((start, phrase)); phrase = []; inPhrase = false }
            } else {
                preroll += win
                if preroll.count > prerollLimit { preroll.removeFirst(preroll.count - prerollLimit) }
                if speaking { inPhrase = true; phrase = preroll; start = pos - preroll.count; preroll = [] }
            }
        }
        if inPhrase, !phrase.isEmpty { out.append((start, phrase)) }
        // The silence added after the recording is not part of it.
        return out.map { (s, p) in (s, Array(p.prefix(max(0, samples.count - s)))) }.filter { !$0.1.isEmpty }
    }

    /// A filler sound on its own: «э-э», «Аа.», «м-м,».
    public static func isFiller(_ word: String) -> Bool {
        let core = word.lowercased().trimmingCharacters(in: .punctuationCharacters.subtracting(CharacterSet(charactersIn: "-")))
        return !core.isEmpty && core.range(of: #"^(э+|а+|м+|ээ+|мм+)(-(э+|а+|м+))*$"#, options: .regularExpression) != nil
    }

    /// A piece of speech (people often talk without pauses, and «э-э» is voice to the VAD) → phrases one can keep or
    /// drop: a sentence end closes one, a filler is a phrase of its own, a comma closes one of 5+ words. Each runs
    /// from just before its first word to where the next begins.
    public static func split(_ words: [TimedWord], start: Double, end: Double) -> [(start: Double, end: Double, words: [TimedWord])] {
        var groups: [[TimedWord]] = [], cur: [TimedWord] = []
        for w in words {
            if isFiller(w.w) {
                if !cur.isEmpty { groups.append(cur); cur = [] }
                groups.append([w]); continue
            }
            cur.append(w)
            if let c = w.w.last, ".!?…".contains(c) || (c == "," && cur.count >= 5) { groups.append(cur); cur = [] }
        }
        if !cur.isEmpty { groups.append(cur) }
        var out: [(Double, Double, [TimedWord])] = []
        for (i, g) in groups.enumerated() {
            let s = i == 0 ? start : max(out.last?.1 ?? start, g[0].start - 0.06)
            let e = i + 1 < groups.count ? max(s, groups[i + 1][0].start - 0.06) : end
            out.append((s, e, g))
        }
        return out
    }

    /// GigaAM's tokens (a leading space starts a word; a lone space marks the next token as a new word) → words with
    /// times. A word ends where the next begins; the last one at the phrase end. Without token times — the phrase is
    /// shared out by word length.
    public static func words(_ tokens: [(String, Float)], text: String, start: Double, end: Double) -> [TimedWord] {
        var out: [TimedWord] = []
        var newWord = true
        if !tokens.isEmpty, tokens.allSatisfy({ $0.1 >= 0 }) {
            for (tok, t) in tokens {
                let piece = tok.trimmingCharacters(in: .whitespaces)
                if piece.isEmpty { newWord = true; continue }
                let isPunct = piece.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) }
                if (newWord || tok.hasPrefix(" ") || out.isEmpty) && !(isPunct && !out.isEmpty) {
                    out.append(TimedWord(w: piece, start: round3(start + Double(t)), end: 0))
                } else {
                    out[out.count - 1].w += piece
                }
                newWord = false
            }
            for i in out.indices { out[i].end = i + 1 < out.count ? out[i + 1].start : round3(end) }
            if out.map(\.w).joined(separator: " ") == text.split(separator: " ").joined(separator: " ") { return out }
        }
        let plain = text.split(separator: " ").map(String.init)
        let total = Double(plain.reduce(0) { $0 + $1.count + 1 })
        var t = start
        return plain.map { w in
            let d = (end - start) * Double(w.count + 1) / max(total, 1)
            defer { t += d }
            return TimedWord(w: w, start: round3(t), end: round3(t + d))
        }
    }

    static func round3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
}

extension GigaAMRecognizer {
    /// The text and every token with its time from the start of `samples`.
    func decodeTimed(_ samples: [Float]) -> (String, [(String, Float)]) {
        samples.withUnsafeBufferPointer { buf -> (String, [(String, Float)]) in
            guard let res = vera_offline_decode_timed(handle, buf.baseAddress, Int32(buf.count), 16_000) else { return ("", []) }
            defer { vera_result_destroy(res) }
            let text = String(cString: vera_result_text(res))
            let tokens = (0..<vera_result_count(res)).map { (String(cString: vera_result_token(res, $0)), vera_result_time(res, $0)) }
            return (text, tokens)
        }
    }
}
