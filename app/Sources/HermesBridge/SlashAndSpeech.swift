import Foundation

/// What to do with a `slash.exec` / `command.dispatch` answer — the same rules as Hermes' TUI
/// (`ui-tui/src/app/createSlashHandler.ts`).
public enum SlashOutcome: Sendable, Equatable {
    /// `exec` / `plugin`: show the command's output.
    case show(String)
    /// `alias`: run `/<target>` with the same arguments instead.
    case alias(String)
    /// `send` / `skill`: send `message` to the agent; `display` is what the transcript shows (nil → the message).
    case send(message: String, display: String?, notice: String?)
    /// `prefill`: put `message` into the composer (e.g. `/undo` gives back the last message).
    case prefill(String, notice: String?)
    case problem(String)

    public static func from(_ r: JSONValue, command: String) -> SlashOutcome {
        let type = r["type"]?.string
        let output = r["output"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = r["message"]?.string
        let notice = r["notice"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let warning = r["warning"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        switch type {
        case "alias":
            guard let target = r["target"]?.string, !target.isEmpty else { return .problem("/\(command): пустой псевдоним") }
            return .alias(target)
        case "send", "skill":
            guard let m = message?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty else {
                return .problem("/\(command): пустое сообщение")
            }
            let display = r["display"]?.string.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
            return .send(message: m, display: display, notice: notice)
        case "prefill":
            return .prefill(message ?? "", notice: notice)
        default:
            // exec, plugin, or an older bare `{output}`.
            let body = output.flatMap { $0.isEmpty ? nil : $0 } ?? "/\(command): нет вывода"
            return .show(warning.map { "предупреждение: \($0)\n\(body)" } ?? body)
        }
    }
}

/// Turns a streamed answer into speakable phrases: buffers deltas until a sentence ends, strips markdown and emoji.
/// Same idea as Hermes' streaming TTS (sentence by sentence, at least ~20 characters).
public struct SpeechChunker: Sendable {
    private var buffer = ""
    public let minimum: Int
    /// Keep Silero v5_6's marks on single words — «**слово**» (emphasis) and «*слово*» (a question's centre) — for a
    /// voice that speaks them (the Mac's and the phone's Silero); off, every star goes.
    public var keepStress: Bool

    public init(minimum: Int = 20, keepStress: Bool = false) { self.minimum = minimum; self.keepStress = keepStress }

    /// Add streamed text; returns the phrases that are complete now.
    public mutating func add(_ delta: String) -> [String] {
        buffer += delta
        var out: [String] = []
        while let cut = Self.sentenceEnd(in: buffer, minimum: minimum) {
            let phrase = String(buffer[..<cut])
            buffer = String(buffer[cut...])
            let clean = Self.speakable(phrase, keepStress: keepStress)
            if !clean.isEmpty { out.append(clean) }
        }
        return out
    }

    /// The rest, when the answer is complete.
    public mutating func flush() -> [String] {
        let clean = Self.speakable(buffer, keepStress: keepStress)
        buffer = ""
        return clean.isEmpty ? [] : [clean]
    }

    public mutating func reset() { buffer = "" }

    /// The index just after the first sentence end (`.`, `!`, `?`, newline) at or after `minimum` characters.
    static func sentenceEnd(in text: String, minimum: Int) -> String.Index? {
        var count = 0
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            count += 1
            let next = text.index(after: i)
            if count >= minimum {
                if ch == "\n" { return next }
                // An ellipsis ("...", "…") pauses a sentence, it does not end it.
                let ellipsis = ch == "." && i > text.startIndex && text[text.index(before: i)] == "."
                if ".!?".contains(ch), !ellipsis {
                    // A sentence ends only when followed by a space or a newline (not "3.14").
                    if next < text.endIndex, text[next] == " " || text[next] == "\n" { return next }
                }
            }
            i = next
        }
        return nil
    }

    /// Without markdown marks, code fences, links' URLs and emoji: what a voice should say.
    public static func speakable(_ text: String, keepStress: Bool = false) -> String {
        var s = text
        if keepStress {
            s = s.replacing(/\*{3,}/, with: "")   // «***bold italic***» is markdown, not a Silero mark
            // One word in stars survives the markdown strip: \u{E000}/\u{E001} for «**», \u{E002} for «*».
            s = s.replacing(/\*\*([\p{L}\-]+)\*\*/) { "\u{E000}" + $0.output.1 + "\u{E001}" }
            s = s.replacing(/(^|[^\p{L}*])\*([\p{L}\-]+)\*(?![\p{L}*])/) { $0.output.1 + "\u{E002}" + $0.output.2 + "\u{E002}" }
        }
        s = s.replacing(/```[\s\S]*?```/, with: " ")
        s = s.replacing(/\[([^\]]*)\]\([^)]*\)/) { String($0.output.1) }
        s = s.replacing(/https?:\/\/\S+/, with: "ссылка")
        s = s.replacing(/[*_`#>|~]+/, with: "")
        s = String(s.unicodeScalars.filter { !($0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0x2000)) })
        s = s.replacing(/\s+/, with: " ")
        if keepStress {
            s = s.replacingOccurrences(of: "\u{E000}", with: "**").replacingOccurrences(of: "\u{E001}", with: "**")
                 .replacingOccurrences(of: "\u{E002}", with: "*")
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A spoken answer to the agent's approval question: only short, unambiguous phrases count.
public enum VoiceApproval: Sendable, Equatable {
    case once, deny

    /// The whole phrase, said while the agent's question about a permission is open (the board lists these).
    public static let yes = ["да", "разреши", "разрешаю", "можно", "давай", "да разреши", "окей", "ок"]
    public static let no = ["нет", "запрети", "запрещаю", "нельзя", "не надо", "отмена", "стоп"]

    public static func parse(_ text: String) -> VoiceApproval? {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if yes.contains(t) { return .once }
        if no.contains(t) { return .deny }
        return nil
    }
}

/// What of a streamed answer is for the voice. In a voice channel Hermes puts the spoken line first, in `<say>…</say>`
/// (vera-context tells it so): natural speech — no paths, links or code; the details follow as text for the screen.
/// Then only that line is spoken. An answer without the tag is spoken whole, as before. The decision is made by the
/// answer's first characters; nothing is guessed from its content.
public struct SpokenReply: Sendable {
    public static let open = "<say>", close = "</say>"
    public enum Mode: Sendable, Equatable { case undecided, tagged, after, plain }
    public private(set) var mode: Mode = .undecided
    private var buffer = ""

    public init() {}

    public mutating func reset() { mode = .undecided; buffer = "" }

    /// The next streamed piece → the part of it to speak (maybe empty).
    public mutating func add(_ delta: String) -> String {
        buffer += delta
        var out = ""
        while true {
            switch mode {
            case .undecided:
                let head = buffer.drop { $0.isWhitespace }
                if head.hasPrefix(Self.open) {
                    mode = .tagged; buffer = String(head.dropFirst(Self.open.count)); continue
                }
                if Self.open.hasPrefix(head) { return out }        // still could be the tag
                mode = .plain; continue
            case .plain:
                out += buffer; buffer = ""; return out
            case .tagged:
                if let r = buffer.range(of: Self.close) {
                    out += buffer[..<r.lowerBound]; buffer = ""; mode = .after; return out
                }
                // Keep back what may be the start of the closing tag.
                let keep = (1..<Self.close.count).reversed().first { buffer.hasSuffix(Self.close.prefix($0)) } ?? 0
                out += buffer.dropLast(keep); buffer = String(buffer.suffix(keep)); return out
            case .after:
                buffer = ""; return out
            }
        }
    }

    /// The end of the answer: what is left to speak.
    public mutating func finish() -> String {
        defer { buffer = "" }
        switch mode {
        case .undecided, .plain: return buffer
        case .tagged: return buffer
        case .after: return ""
        }
    }

    /// The spoken part of a whole text at once (a word in the middle of the turn, `message.interim`): inside the tag
    /// when it has one, all of it otherwise.
    public static func spoken(_ whole: String) -> String {
        var r = SpokenReply()
        return r.add(whole) + r.finish()
    }

    /// The answer as shown: the tags taken away (the spoken line stays, as its first paragraph); while it streams, an
    /// unfinished tag at the end is hidden too.
    public static func shown(_ text: String) -> String {
        guard text.contains("<") else { return text }
        var t = text.replacingOccurrences(of: open, with: "").replacingOccurrences(of: close, with: "")
        for tag in [open, close] {
            if let k = (1..<tag.count).reversed().first(where: { t.hasSuffix(tag.prefix($0)) }) { t.removeLast(k) }
        }
        return t.replacingOccurrences(of: "\n\n\n", with: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
