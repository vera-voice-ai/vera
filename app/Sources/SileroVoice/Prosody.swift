import Foundation

/// Silero v5_6's intonation, ported from `apply_tts` in `multi_acc_v3_package.py` (`v5_6_ru.pt`): every symbol gets
/// the type of its sentence (statement, wh-question, yes/no question, alternative, tag question, exclamation — +6
/// where the sentence holds an emphasis) and a focus level (3 on the letters of a word in stars). Both go into the
/// duration and pitch predictors. Marks in the text:
///   «**слово**» — emphasis: the word is stressed, and its sentence speaks slower around it;
///   «*слово*»   — focus: the centre of a yes/no question («ты *отправил*?»).
/// With a mark in a text of several sentences the original predicts each marked sentence on its own window and
/// glues it into the whole (`SpeechPlan.windows`), as here.
struct ProsodyRules {
    let types: [String: Int64]
    let whForms: Set<String>
    let fillers: Set<String>
    let tag: String
    let quoteOpen: Set<Unicode.Scalar>, quoteClose: Set<Unicode.Scalar>
    let focusSkip: Set<Unicode.Scalar>
    let intensity: Int64
    /// Whether the pitch predictor knows the emphasis types (12 rows); v5_6_ru's knows only 6 — pitch then comes
    /// from the base types.
    let emphasisPitch: Bool
    var count: Int64 { Int64(types.count) }

    init(json: [String: Any]) throws {
        guard let t = json["types"] as? [String: Int], let wh = json["wh_forms"] as? [String],
              let fil = json["leading_fillers"] as? [String], let tag = json["tag"] as? String,
              let qo = json["quote_open"] as? [String], let qc = json["quote_close"] as? [String],
              let skip = json["focus_skip"] as? String, let i = json["intensity"] as? Int,
              let ep = json["emph_pitch"] as? Bool else { throw SileroError.data("prosody") }
        types = t.mapValues(Int64.init); whForms = Set(wh); fillers = Set(fil); self.tag = tag
        quoteOpen = Set(qo.compactMap(\.unicodeScalars.first)); quoteClose = Set(qc.compactMap(\.unicodeScalars.first))
        focusSkip = Set(skip.unicodeScalars); intensity = Int64(i); emphasisPitch = ep
    }

    // MARK: Sentence types (classify_text)

    /// SENT_SPLIT_RE = (?<=[.!?])\s+ — the whitespace runs that follow . ! ?, as ranges.
    static func sentenceBreaks(_ s: Scalars) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var i = 1
        while i < s.count {
            if s[i].properties.isWhitespace, ".!?".unicodeScalars.contains(s[i - 1]) {
                var j = i
                while j < s.count, s[j].properties.isWhitespace { j += 1 }
                out.append(i..<j); i = j
            } else { i += 1 }
        }
        return out
    }

    static func pyStrip(_ s: Scalars) -> Scalars {
        var a = 0, b = s.count
        while a < b, s[a].properties.isWhitespace { a += 1 }
        while b > a, s[b - 1].properties.isWhitespace { b -= 1 }
        return Scalars(s[a..<b])
    }

    func stripQuotes(_ s: Scalars) -> Scalars {
        var t = Self.pyStrip(s)
        while let f = t.first, quoteOpen.contains(f) { t = Self.pyStrip(Scalars(t.dropFirst())) }
        while let l = t.last, quoteClose.contains(l) { t = Self.pyStrip(Scalars(t.dropLast())) }
        return t
    }

    func hasWhPrefix(_ text: String) -> Bool {
        // WORD_RE = [а-яёa-z]+ over the lower-cased text, the first 8; leading fillers skipped, then up to 4 words.
        var words: [String] = [], cur: Scalars = []
        func isWordChar(_ c: Unicode.Scalar) -> Bool {
            (c.value >= 0x430 && c.value <= 0x44F) || c == "ё" || (c.value >= 0x61 && c.value <= 0x7A)
        }
        for c in text.lowercased().unicodeScalars {
            if isWordChar(c) { cur.append(c) } else if !cur.isEmpty { words.append(str(cur)); cur = [] }
        }
        if !cur.isEmpty { words.append(str(cur)) }
        var content: [String] = []
        for w in words.prefix(8) where !fillers.contains(w) {
            content.append(w)
            if content.count >= 4 { break }
        }
        return content.contains { whForms.contains($0) }
    }

    func classify(sentence: String) -> String {
        let s = Self.pyStrip(Scalars(sentence.unicodeScalars))
        if s.isEmpty { return "st" }
        let clean = stripQuotes(s)
        if clean.isEmpty { return "st" }
        var tail = clean
        let t = str(tail)
        if t.hasSuffix("?!") || t.hasSuffix("?..") || t.hasSuffix("?...") {
            while let l = tail.last, l == "." || l == "!" { tail.removeLast() }
        }
        if tail.last == "?" {
            // _normalize_for_clf: quotes off, no "+", ё → е, whitespace collapsed
            var q = stripQuotes(tail).filter { $0 != "+" }.map { $0 == "ё" ? "е" : ($0 == "Ё" ? "Е" : $0) }
            q = Self.pyStrip(Scalars(sub(str(q), #"\s+"#, " ").unicodeScalars))
            let qs = str(q), range = NSRange(location: 0, length: (qs as NSString).length)
            if Regexes.shared[tag, options: .caseInsensitive]?.firstMatch(in: qs, range: range) != nil { return "tag_q" }
            if hasWhPrefix(qs) { return "wh_q" }
            if Regexes.shared[#"\bили\b"#, options: .caseInsensitive]?.firstMatch(in: qs, range: range) != nil { return "alternative_q" }
            return "general_q"
        }
        if clean.last == "!" { return "exclam" }
        return "st"
    }

    /// classify_text: one type per sentence of the text.
    func classify(text: String) -> [String] {
        let s = Self.pyStrip(Scalars(text.unicodeScalars))
        if s.isEmpty { return ["st"] }
        var parts: [Scalars] = [], pos = 0
        for r in Self.sentenceBreaks(s) { parts.append(Scalars(s[pos..<r.lowerBound])); pos = r.upperBound }
        parts.append(Scalars(s[pos...]))
        let types = parts.map(Self.pyStrip).filter { !$0.isEmpty }.map { classify(sentence: str($0)) }
        return types.isEmpty ? ["st"] : types
    }
}

/// What the networks are asked for one text: the symbols, their types and focus, and how pitch and durations are
/// predicted (`prosody(_:)`).
public struct SpeechPlan: Sendable, Equatable {
    public let ids: [Int64]
    /// Types the model call gets (emphasized sentences +6) and the same without the emphasis.
    public let types: [Int64], baseTypes: [Int64]
    public let focus: [Int64]
    /// One sentence with an emphasis: pitch is predicted from the base types and used as is (no near-zero clean-up).
    public let pitchFromBase: Bool
    /// Several sentences with a mark: each marked sentence predicted on its own window (nil — the whole at once).
    public let windows: [Window]?
    /// The first sentence holds the emphasis: the model's duration rules for that (`SileroVoice.durations`).
    public let emphasisFirst: Bool

    public struct Window: Sendable, Equatable {
        /// The sentence a..<b; the duration window lo..<hi with its neighbours; its type runs a..<typeEnd.
        public let a, b, lo, hi, typeEnd: Int
        public let type, pitchType: Int64
        public let emphasized: Bool
    }
}

/// The duration and pitch predictors (ONNX in `SileroVoice`), one call per window.
public protocol ProsodyNets {
    func logDurations(seq: [Int64], types: [Int64], focus: [Int64]) throws -> [Float]
    func pitch(seq: [Int64], types: [Int64], focus: [Int64]) throws -> [Float]
}

extension SileroText {
    /// The plan for one text (already through `SpeechText.forVoice`, marks kept); nil when there is nothing to say.
    /// Throws on a broken emphasis mark (the original's ValueError), and when the homograph BERT fails.
    public func plan(_ input: String, scorer: HomographScorer) throws -> SpeechPlan? {
        var text = input
        var hasEmphasis = false
        var emphasisGroups = Set<Int>()
        if text.contains("**") {
            let ns = text as NSString, all = NSRange(location: 0, length: ns.length)
            let emph = Regexes.shared[#"\*\*([^*\s]+)\*\*"#]!
            let n = emph.numberOfMatches(in: text, range: all)
            if Self.countPairs(text) != 2 * n { throw SileroError.markup }
            if n > 0 {
                hasEmphasis = true
                let star = Regexes.shared[#"(\*{1,2})([^*\s]+)\1"#]!
                for (i, m) in star.matches(in: text, range: all).enumerated() where m.range(at: 1).length == 2 {
                    emphasisGroups.insert(i)
                }
                text = emph.stringByReplacingMatches(in: text, range: all, withTemplate: "*$1*")
            }
        }
        var marked: String?
        if text.contains("*") { marked = text; text = text.replacingOccurrences(of: "*", with: "") }

        guard let prepared = prepare(text) else { return nil }
        let ids = ids(accented: try accent(prepared, scorer: scorer))
        let n = ids.count
        guard n >= 2 else { return nil }
        var focus = [Int64](repeating: 0, count: n)
        if let marked {
            // The marked words found again in the accented raw text, then laid over the symbols by position.
            let accentedRaw = try accent(marked.replacingOccurrences(of: "*", with: ""), scorer: scorer)
            var words = Self.pyWords(marked).filter { $0.contains("*") }
                .map { $0.replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "+", with: "").lowercased() }
            var out: [String] = []
            for w in Self.pyWords(accentedRaw) {
                let c = w.replacingOccurrences(of: "+", with: "").lowercased()
                if let i = words.firstIndex(of: c) { out.append("*" + w + "*"); words.remove(at: i) } else { out.append(w) }
            }
            focus = focusMask(out.joined(separator: " "), length: n)
        }

        // Sentences over the symbols themselves (sos and eos aside), and their types.
        let inner = ids.dropFirst().dropLast().map { idToSymbol[$0] ?? " " }
        let sentence = sentenceIds(Scalars(inner))
        var spans: [(a: Int, b: Int)] = []
        for k in 0..<((sentence.last ?? -1) + 1) {
            let idx = sentence.indices.filter { sentence[$0] == k }.map { $0 + 1 }
            guard let a = idx.first, var b = idx.last.map({ $0 + 1 }) else { continue }
            while b > a, inner[b - 2] == " " { b -= 1 }
            spans.append((a, b))
        }
        var kinds = prosody.classify(text: text)
        if kinds.count != spans.count {
            kinds = spans.map { prosody.classify(sentence: str(inner[($0.a - 1)..<($0.b - 1)].filter { $0 != "+" })) }
        }
        var emphasized = Set<Int>(), group = -1
        if n > 2 {
            for p in 1..<(n - 1) where focus[p] > 0 && (p == 1 || focus[p - 1] == 0) {
                group += 1
                if emphasisGroups.contains(group), let k = spans.firstIndex(where: { $0.a <= p && p < $0.b }) { emphasized.insert(k) }
            }
        }
        func types(_ emph: Set<Int>) -> [Int64] {
            let tids = kinds.enumerated().map { (prosody.types[$0.element] ?? 0) + (emph.contains($0.offset) ? prosody.count : 0) }
            let values = sentence.map { tids.isEmpty ? 0 : tids[min($0, tids.count - 1)] }
            return Self.place(values, length: n, tail: values.last ?? 0)
        }
        let full = types(emphasized), base = types([])

        var windows: [SpeechPlan.Window]?
        if marked != nil && spans.count > 1 {
            windows = []
            for (k, s) in spans.enumerated() where focus[s.a..<s.b].contains(where: { $0 != 0 }) {
                var tid = prosody.types[kinds[k]] ?? 0, pitchTid = tid
                let emph = emphasized.contains(k)
                if emph { tid += prosody.count; if prosody.emphasisPitch { pitchTid = tid } }
                let last = k + 1 == spans.count
                windows?.append(.init(a: s.a, b: s.b, lo: k > 0 ? spans[k - 1].a : s.a, hi: last ? s.b : spans[k + 1].b,
                                      typeEnd: last ? s.b : spans[k + 1].a, type: tid, pitchType: pitchTid, emphasized: emph))
            }
        }
        return SpeechPlan(ids: ids, types: full, baseTypes: base, focus: focus,
                          pitchFromBase: windows == nil && hasEmphasis && !prosody.emphasisPitch, windows: windows,
                          emphasisFirst: full[0] >= prosody.count)
    }

    /// parse_focus_from_text: the intensity on the symbols of a starred word (not on its punctuation), by position in
    /// the lower-cased text with "-" read as a space.
    func focusMask(_ text: String, length: Int) -> [Int64] {
        var flags: [Bool] = [], inFocus = false
        for c in text.unicodeScalars {
            if c == "*" { inFocus.toggle(); continue }
            flags.append(inFocus)
        }
        let processed = text.replacingOccurrences(of: "*", with: "").lowercased().replacingOccurrences(of: "-", with: " ")
        var values: [Int64] = []
        for (i, c) in processed.unicodeScalars.enumerated() where symbolToId[c] != nil {
            let flag = i < flags.count ? flags[i] : false
            values.append(flag && !prosody.focusSkip.contains(c) ? prosody.intensity : 0)
        }
        return Self.place(values, length: length, tail: 0)
    }

    /// char_sent_ids: the sentence number of every symbol; the whitespace after a sentence belongs to it.
    func sentenceIds(_ s: Scalars) -> [Int] {
        var ids: [Int] = [], pos = 0, k = 0
        for r in ProsodyRules.sentenceBreaks(s) {
            ids += Array(repeating: k, count: r.upperBound - pos); pos = r.upperBound; k += 1
        }
        return ids + Array(repeating: k, count: s.count - pos)
    }

    /// place_tokens: values on the symbols after sos; sos takes the first value, eos the tail.
    static func place(_ values: [Int64], length: Int, tail: Int64) -> [Int64] {
        var out = [Int64](repeating: 0, count: length)
        guard !values.isEmpty, length > 0 else { return out }
        for (i, v) in values.enumerated() where i + 1 < length - 1 { out[i + 1] = v }
        out[0] = values[0]
        out[length - 1] = tail
        return out
    }

    /// Python's str.count('**'): non-overlapping pairs of stars.
    static func countPairs(_ s: String) -> Int {
        let c = Array(s.unicodeScalars)
        var n = 0, i = 0
        while i + 1 < c.count { if c[i] == "*" && c[i + 1] == "*" { n += 1; i += 2 } else { i += 1 } }
        return n
    }

    /// Python's str.split(): words between runs of whitespace.
    static func pyWords(_ s: String) -> [String] { BertTokenizer.pySplit(Scalars(s.unicodeScalars)).map(str) }
}

extension SpeechPlan {
    /// Frames per symbol and pitch per symbol, as the original's apply_tts and model forward make them.
    public func prosody(_ nets: ProsodyNets) throws -> (durations: [Int], pitch: [Float]) {
        let n = ids.count
        let first = ids[0], last = ids[n - 1]
        var raw: [Float], pitch: [Float]
        if let windows {
            let zero = [Int64](repeating: 0, count: n)
            pitch = try nets.pitch(seq: ids, types: baseTypes, focus: zero)
            raw = try nets.logDurations(seq: ids, types: baseTypes, focus: zero).map { Foundation.exp($0) - 1 }
            for w in windows {
                // pitch: the sentence alone, between sos and eos, all of its type
                let seq = [first] + ids[w.a..<w.b] + [last]
                let p = try nets.pitch(seq: seq, types: Array(repeating: w.pitchType, count: seq.count),
                                       focus: [focus[w.a]] + focus[w.a..<w.b] + [0])
                pitch.replaceSubrange(w.a..<w.b, with: p[1..<(p.count - 1)])
                // durations: with the neighbours as context, only this sentence taken back
                var f = zero
                f.replaceSubrange(w.a..<w.b, with: focus[w.a..<w.b])
                var t = baseTypes
                for i in w.a..<w.typeEnd { t[i] = w.type }
                let d = try nets.logDurations(seq: [first] + ids[w.lo..<w.hi] + [last],
                                              types: [t[w.lo]] + t[w.lo..<w.hi] + [t[w.hi - 1]],
                                              focus: [f[w.lo]] + f[w.lo..<w.hi] + [0])
                // the emphatic predictor puts the opening silence on the first symbol of its type: keep the base there
                let a0 = w.emphasized ? w.a + 1 : w.a, s = a0 - w.lo + 1
                if a0 < w.b { raw.replaceSubrange(a0..<w.b, with: d[s..<(s + w.b - a0)].map { Foundation.exp($0) - 1 }) }
            }
        } else {
            // the original asks for the base-type pitch first, then the model predicts durations, then its own pitch
            let given = pitchFromBase ? try nets.pitch(seq: ids, types: baseTypes, focus: focus) : nil
            raw = try nets.logDurations(seq: ids, types: types, focus: focus).map { Foundation.exp($0) - 1 }
            pitch = try given ?? nets.pitch(seq: ids, types: types, focus: focus).map { abs($0) < 0.001 ? 0 : $0 }
        }
        return (SileroVoice.durations(raw, emphasis: emphasisFirst), pitch)
    }
}
