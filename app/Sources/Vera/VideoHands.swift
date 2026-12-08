import Foundation
import HermesBridge
import VeraEars
import VeraVideo

/// The Mac's hands for the owner's shorts (plugin vera-mac): what Hermes asks for, done here with the box's ears and
/// ffmpeg. The videos live in one folder of the owner's (`~/Movies/Шортсы Веры`: he drops recordings there, the
/// finished shorts land in `готовые/`); names only, never paths — nothing outside that folder is read or written.
/// Mechanics only: Hermes reads the transcript and decides which phrases stay; here they are cut and joined.
enum VideoHands {
    static let extensions: Set<String> = ["mov", "mp4", "m4v"]
    static var folder: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: "Movies/Шортсы Веры") }
    static var ready: URL { folder.appending(path: "готовые") }
    static var transcripts: URL { folder.appending(path: ".расшифровки") }
    static let maxSend = 50 * 1024 * 1024      // Telegram's bot limit for what Hermes sends

    struct Failure: LocalizedError {
        let text: String
        init(_ text: String) { self.text = text }
        var errorDescription: String? { text }
    }

    /// The box's ffmpeg: `<payload>/tools/ffmpeg-*/ffmpeg` (Hermes' own tools in the bundle).
    static func ffmpeg(_ runtime: HermesRuntime = .resolve()) -> URL? {
        let tools = runtime.payload.appending(path: "tools")
        let dirs = (try? FileManager.default.contentsOfDirectory(atPath: tools.path)) ?? []
        return dirs.filter { $0.hasPrefix("ffmpeg-") }.sorted().last
            .map { tools.appending(path: "\($0)/ffmpeg") }
            .flatMap { FileManager.default.isExecutableFile(atPath: $0.path) ? $0 : nil }
    }

    static func renderer() throws -> ShortRenderer {
        guard let f = ffmpeg() else { throw Failure("ffmpeg нет в коробке Веры") }
        return ShortRenderer(ffmpeg: f)
    }

    /// A plain name inside the folder (or `готовые/`), nothing else.
    static func file(_ name: String, in dir: URL = folder) throws -> URL {
        let base = (name.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent.trimmingCharacters(in: .whitespaces)
        guard !base.isEmpty, !base.hasPrefix("."), base == name.trimmingCharacters(in: .whitespaces) else {
            throw Failure("нужно имя файла из папки «Шортсы Веры», без пути")
        }
        let url = dir.appending(path: base)
        guard FileManager.default.fileExists(atPath: url.path) else { throw Failure("в «\(dir.lastPathComponent)» нет «\(base)»") }
        return url
    }

    // MARK: Actions

    static func inbox() -> String {
        let fm = FileManager.default
        try? fm.createDirectory(at: ready, withIntermediateDirectories: true)
        func list(_ dir: URL) -> [String] {
            let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
            let f = DateFormatter(); f.dateFormat = "dd.MM HH:mm"
            return ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? [])
                .filter { extensions.contains($0.pathExtension.lowercased()) && !$0.lastPathComponent.hasPrefix(".") }
                .compactMap { u -> (String, Date)? in
                    guard let v = try? u.resourceValues(forKeys: Set(keys)) else { return nil }
                    let mb = String(format: "%.0f МБ", Double(v.fileSize ?? 0) / 1_048_576)
                    let done = fm.fileExists(atPath: transcripts.appending(path: u.lastPathComponent + ".json").path) ? ", расшифровано" : ""
                    let date = v.contentModificationDate ?? .distantPast
                    return ("\(u.lastPathComponent) (\(mb), \(f.string(from: date))\(done))", date)
                }
                .sorted { $0.1 > $1.1 }.map(\.0)
        }
        let src = list(folder), out = list(ready)
        return (src.isEmpty ? "В «Шортсы Веры» видео нет — владелец кладёт записи в ~/Movies/Шортсы Веры."
                            : "Записи: " + src.prefix(20).joined(separator: "; "))
            + (out.isEmpty ? "" : "\nГотовые: " + out.prefix(20).joined(separator: "; "))
    }

    /// Phrases with times, saved for render; the answer is one line per phrase for Hermes to choose from.
    static func transcribe(_ name: String) throws -> String {
        let src = try file(name)
        guard let ears = EarsRuntime.resolve() else { throw Failure("ушей нет в коробке") }
        let r = try renderer()
        let info = try r.probe(src)
        let t = try TimedTranscriber.transcribe(try r.samples(src), runtime: ears)
        try FileManager.default.createDirectory(at: transcripts, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try enc.encode(t).write(to: transcripts.appending(path: src.lastPathComponent + ".json"))
        let frame = Short.resolve(.auto, width: info.width, height: info.height)
        return "\(src.lastPathComponent): \(info.width)×\(info.height), \(String(format: "%.1f", info.duration)) с, кадр по умолчанию — "
            + (frame == .crop ? "crop (вертикаль)" : "fit (горизонталь на размытом фоне)") + ". Фразы (id  начало–конец  текст):\n" + t.lines
    }

    /// `0-4,6,9-12` — phrase ids (ranges inclusive); `all` — every phrase.
    static func ids(_ keep: String, count: Int) throws -> [Int] {
        let k = keep.replacingOccurrences(of: " ", with: "")
        if k.lowercased() == "all" || k == "все" { return Array(0..<count) }
        var out: [Int] = []
        for part in k.split(separator: ",") {
            let ends = part.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
            guard ends.count == 1 || ends.count == 2, ends.allSatisfy({ $0 != nil }) else { throw Failure("keep: «\(part)» — нужны номера фраз, например 0-4,6,9-12") }
            let a = ends[0]!, b = ends.last!!
            guard a <= b, a >= 0, b < count else { throw Failure("keep: фраз \(count), «\(part)» вне их") }
            out += Array(a...b)
        }
        guard !out.isEmpty else { throw Failure("keep пустой") }
        return out
    }

    static func render(_ name: String, keep: String, frame: String, captions: Bool) throws -> String {
        let src = try file(name)
        let tURL = transcripts.appending(path: src.lastPathComponent + ".json")
        guard let data = try? Data(contentsOf: tURL), let t = try? JSONDecoder().decode(TimedTranscript.self, from: data) else {
            throw Failure("сначала transcribe «\(src.lastPathComponent)»")
        }
        let chosen = try ids(keep, count: t.segments.count)
        let segs = chosen.map { t.segments[$0] }
        let spans = Short.merge(segs.map { Short.Span($0.start, $0.end) }, duration: t.duration)
        let words = captions ? segs.flatMap { $0.words.map { Short.Word($0.w, $0.start, $0.end) } } : nil
        let out = ready.appending(path: src.deletingPathExtension().lastPathComponent + "-short.mp4")
        let length = try renderer().render(source: src, spans: spans, words: words,
                                           frame: Short.Frame(rawValue: frame) ?? .auto, to: out)
        let size = (try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let warn = length > 60 ? " Длиннее 60 с — для Shorts сократи keep." : ""
        return "готово: готовые/\(out.lastPathComponent) · \(String(format: "%.1f", length)) с · \(String(format: "%.1f", Double(size) / 1_048_576)) МБ · фраз \(chosen.count), кусков \(spans.count).\(warn)"
    }
}
