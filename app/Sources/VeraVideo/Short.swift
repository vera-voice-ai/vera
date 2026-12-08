import Foundation

/// A vertical short (9:16, 1080×1920) from the owner's recording — plugin vera-mac, done on the Mac with the box's
/// ffmpeg. Mechanics only: which pieces stay is decided by Hermes (the plan's `keep`); here they are cut, joined, framed,
/// captioned and the voice is cleaned. Nothing is decided here.
public enum Short {
    public static let width = 1080, height = 1920

    /// A piece of the source to keep, in seconds.
    public struct Span: Codable, Sendable, Equatable {
        public var start: Double
        public var end: Double
        public init(_ start: Double, _ end: Double) { self.start = start; self.end = end }
        public var length: Double { end - start }
    }

    /// A word to show, in the source's time (from the transcript).
    public struct Word: Codable, Sendable, Equatable {
        public var w: String
        public var start: Double
        public var end: Double
        public init(_ w: String, _ start: Double, _ end: Double) { self.w = w; self.start = start; self.end = end }
    }

    /// A caption on the output's timeline.
    public struct Caption: Sendable, Equatable {
        public var start: Double
        public var end: Double
        public var text: String
    }

    /// How the source fills the vertical frame: `crop` — cover and cut the sides (a vertical or near-vertical shot);
    /// `fit` — the whole picture across the width over its own blurred copy (a horizontal screen recording).
    public enum Frame: String, Codable, Sendable, CaseIterable { case auto, crop, fit }

    /// The pieces padded a little (word onsets and tails), joined when the gap between them is short, clamped.
    public static func merge(_ spans: [Span], pad: Double = 0.08, joinGap: Double = 0.2, duration: Double) -> [Span] {
        let padded = spans.filter { $0.end > $0.start }
            .map { Span(max(0, $0.start - pad), min(duration > 0 ? duration : .infinity, $0.end + pad)) }
            .sorted { $0.start < $1.start }
        var out: [Span] = []
        for s in padded {
            if let last = out.last, s.start - last.end <= joinGap { out[out.count - 1].end = max(last.end, s.end) }
            else { out.append(s) }
        }
        return out
    }

    /// Where a source moment lands in the output, or nil when it was cut out.
    public static func outputTime(_ t: Double, spans: [Span]) -> Double? {
        var offset = 0.0
        for s in spans {
            if t >= s.start && t <= s.end { return offset + (t - s.start) }
            offset += s.length
        }
        return nil
    }

    /// Words → short captions (at most `maxWords` words and `maxChars` letters; a phrase-ending mark closes one),
    /// on the output timeline. Words that were cut out are not shown.
    public static func captions(_ words: [Word], spans: [Span], maxWords: Int = 3, maxChars: Int = 18) -> [Caption] {
        var placed: [(String, Double, Double)] = []
        for w in words {
            guard let s = outputTime(w.start + 0.01, spans: spans) else { continue }
            let e = outputTime(min(w.end, w.start + 1.5), spans: spans) ?? s + 0.4
            placed.append((w.w, s, max(e, s + 0.12)))
        }
        var out: [Caption] = [], group: [(String, Double, Double)] = []
        func flush() {
            guard let first = group.first, let last = group.last else { return }
            out.append(Caption(start: first.1, end: last.2, text: group.map(\.0).joined(separator: " ")))
            group = []
        }
        for p in placed {
            let chars = group.map(\.0.count).reduce(0, +) + group.count + p.0.count
            if !group.isEmpty, group.count >= maxWords || chars > maxChars || p.1 - group.last!.2 > 0.6 { flush() }
            group.append(p)
            if let c = p.0.last, ".!?…".contains(c) { flush() }
        }
        flush()
        // A caption stays until the next one starts (no flicker), at most 0.5 s past its last word.
        for i in out.indices {
            let next = i + 1 < out.count ? out[i + 1].start : out[i].end + 0.5
            out[i].end = min(next, out[i].end + 0.5)
        }
        return out
    }

    /// The captions as an ASS script: large white text with a black outline, centred above the lower third
    /// (clear of the app's buttons in Shorts and Reels).
    public static func ass(_ captions: [Caption], font: String = "Helvetica Neue") -> String {
        func ts(_ t: Double) -> String {
            let cs = Int((max(0, t) * 100).rounded())
            return String(format: "%d:%02d:%02d.%02d", cs / 360000, cs / 6000 % 60, cs / 100 % 60, cs % 100)
        }
        func clean(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "{", with: "(")
                .replacingOccurrences(of: "}", with: ")").replacingOccurrences(of: "\n", with: " ")
        }
        var lines = [
            "[Script Info]", "ScriptType: v4.00+", "PlayResX: \(width)", "PlayResY: \(height)", "WrapStyle: 0", "",
            "[V4+ Styles]",
            "Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding",
            "Style: Cap,\(font),78,&H00FFFFFF,&H00FFFFFF,&H00000000,&H64000000,-1,0,0,0,100,100,0,0,1,6,0,2,90,90,560,1",
            "", "[Events]", "Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text"
        ]
        for c in captions { lines.append("Dialogue: 0,\(ts(c.start)),\(ts(c.end)),Cap,,0,0,0,,\(clean(c.text))") }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The frame for a source of this size: vertical-ish → crop, wider → fit.
    public static func resolve(_ frame: Frame, width w: Int, height h: Int) -> Frame {
        guard frame == .auto else { return frame }
        return h > 0 && Double(w) / Double(h) <= 0.8 ? .crop : .fit
    }

    /// ffmpeg's filter graph: the pieces trimmed and joined, the picture framed 9:16 (and captioned), the voice cleaned.
    public static func filterGraph(spans: [Span], frame: Frame, subtitles: String?) -> String {
        var g: [String] = []
        for (i, s) in spans.enumerated() {
            let a = String(format: "%.3f", s.start), b = String(format: "%.3f", s.end)
            let fadeOut = String(format: "%.3f", max(0, s.length - 0.03))
            g.append("[0:v]trim=start=\(a):end=\(b),setpts=PTS-STARTPTS[v\(i)]")
            g.append("[0:a]atrim=start=\(a):end=\(b),asetpts=PTS-STARTPTS,afade=t=in:d=0.02,afade=t=out:st=\(fadeOut):d=0.03[a\(i)]")
        }
        g.append(spans.indices.map { "[v\($0)][a\($0)]" }.joined() + "concat=n=\(spans.count):v=1:a=1[cv][ca]")
        let W = width, H = height
        switch frame {
        case .fit:
            g.append("[cv]split[bg0][fg0]")
            g.append("[bg0]scale=\(W):\(H):force_original_aspect_ratio=increase,crop=\(W):\(H),gblur=sigma=40,eq=brightness=-0.18[bg]")
            g.append("[fg0]scale=\(W):-2[fg]")
            g.append("[bg][fg]overlay=(W-w)/2:(H-h)/2,setsar=1[fv]")
        default:
            g.append("[cv]scale=\(W):\(H):force_original_aspect_ratio=increase,crop=\(W):\(H),setsar=1[fv]")
        }
        if let subtitles { g.append("[fv]ass=filename='\(escapeFilterPath(subtitles))'[v]") }
        else { g.append("[fv]null[v]") }
        g.append("[ca]highpass=f=80,afftdn=nr=12:nf=-40,loudnorm=I=-14:TP=-1.5:LRA=11,aresample=48000[a]")
        return g.joined(separator: ";\n") + "\n"
    }

    static func escapeFilterPath(_ p: String) -> String {
        p.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ":", with: "\\:")
            .replacingOccurrences(of: "'", with: "\\'")
    }

    /// Width, height (after the recording's rotation) and duration, from what ffmpeg says about the file.
    public static func probe(_ ffmpegLog: String) -> (width: Int, height: Int, duration: Double)? {
        var w = 0, h = 0, d = 0.0, rotated = false
        for line in ffmpegLog.split(separator: "\n") {
            if line.contains("Duration:"), let r = line.range(of: #"Duration: (\d+):(\d+):(\d+(\.\d+)?)"#, options: .regularExpression) {
                let parts = line[r].dropFirst("Duration: ".count).split(separator: ":").compactMap { Double($0) }
                if parts.count == 3 { d = parts[0] * 3600 + parts[1] * 60 + parts[2] }
            }
            if w == 0, line.contains("Video:"), let r = line.range(of: #", (\d{2,5})x(\d{2,5})"#, options: .regularExpression) {
                let dims = line[r].dropFirst(2).split(separator: "x").compactMap { Int($0) }
                if dims.count == 2 { w = dims[0]; h = dims[1] }
            }
            if line.contains("rotation of"), line.contains("90") { rotated = true }
        }
        guard w > 0, h > 0 else { return nil }
        return rotated ? (h, w, d) : (w, h, d)
    }
}

/// Runs the box's ffmpeg.
public struct ShortRenderer: Sendable {
    public let ffmpeg: URL
    public init(ffmpeg: URL) { self.ffmpeg = ffmpeg }

    public enum Failure: LocalizedError {
        case ffmpeg(String), source(String), nothing
        public var errorDescription: String? {
            switch self {
            case .ffmpeg(let s): "ffmpeg: \(s)"
            case .source(let s): "не прочитал видео: \(s)"
            case .nothing: "нечего склеивать — ни одного куска"
            }
        }
    }

    @discardableResult
    func run(_ args: [String]) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = ffmpeg
        p.arguments = args
        p.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let data = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    public func probe(_ file: URL) throws -> (width: Int, height: Int, duration: Double) {
        let (_, log) = try run(["-hide_banner", "-nostdin", "-i", file.path])
        guard let info = Short.probe(log) else { throw Failure.source(file.lastPathComponent) }
        return info
    }

    /// The source's sound as 16 kHz mono floats, for the ears.
    public func samples(_ file: URL) throws -> [Float] {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "vera-video-\(UUID().uuidString).f32")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let (code, log) = try run(["-v", "error", "-nostdin", "-y", "-i", file.path, "-vn", "-ac", "1", "-ar", "16000",
                                   "-af", "highpass=f=80", "-f", "f32le", tmp.path])
        guard code == 0 else { throw Failure.ffmpeg(String(log.suffix(300))) }
        let data = try Data(contentsOf: tmp)
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    /// Cuts, joins, frames, captions and encodes. Returns the output's length in seconds.
    @discardableResult
    public func render(source: URL, spans: [Short.Span], words: [Short.Word]?, frame: Short.Frame, to out: URL) throws -> Double {
        guard !spans.isEmpty else { throw Failure.nothing }
        let info = try probe(source)
        let work = FileManager.default.temporaryDirectory.appending(path: "vera-short-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        var subs: String?
        if let words, !words.isEmpty {
            let file = work.appending(path: "captions.ass")
            try Short.ass(Short.captions(words, spans: spans)).write(to: file, atomically: true, encoding: .utf8)
            subs = file.path
        }
        let graph = work.appending(path: "graph.txt")
        try Short.filterGraph(spans: spans, frame: Short.resolve(frame, width: info.width, height: info.height), subtitles: subs)
            .write(to: graph, atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        let part = out.deletingLastPathComponent().appending(path: ".\(out.lastPathComponent).part.mp4")
        let (code, log) = try run(["-hide_banner", "-nostdin", "-y", "-i", source.path, "-/filter_complex", graph.path,
                                   "-map", "[v]", "-map", "[a]", "-c:v", "h264_videotoolbox", "-b:v", "8M", "-profile:v", "high",
                                   "-r", "30", "-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart", part.path])
        guard code == 0 else { try? FileManager.default.removeItem(at: part); throw Failure.ffmpeg(String(log.suffix(400))) }
        if FileManager.default.fileExists(atPath: out.path) { try FileManager.default.removeItem(at: out) }
        try FileManager.default.moveItem(at: part, to: out)
        return spans.reduce(0) { $0 + $1.length }
    }
}
