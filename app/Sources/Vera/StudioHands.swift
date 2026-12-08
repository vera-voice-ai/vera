import Foundation
import HermesBridge

/// The Mac's studio (plugin vera-mac, tool `mac_studio`): heroes — a look sheet and a voice — and shorts made of
/// pictures and their voices, by a project Hermes writes. Mechanics only: what to draw and what is said is Hermes';
/// the engine (`hermes-plugin/vera-mac/hands/studio.py`) draws with FLUX.2 klein, speaks with Qwen3-TTS, joins with the
/// box's ffmpeg. Its Python and models live in Vera's data (`<data>/studio`, `scripts/studio-setup.sh`, pinned in
/// `studio.lock.json`) — an agreed exception to the box. Everything lands in the owner's folder:
/// `~/Movies/Шортсы Веры/студия/герои/<id>`, `…/студия/<name>` (the project), finished shorts in `готовые/`.
enum StudioHands {
    static var folder: URL { VideoHands.folder.appending(path: "студия") }
    static var heroes: URL { folder.appending(path: "герои") }
    typealias Failure = VideoHands.Failure

    /// The render in progress (one at a time: the models take most of the memory) — `студия/.render` holds its name
    /// and pid, so any Vera process (the app, `Vera --studio status`) sees the same job.
    private static var jobFile: URL { folder.appending(path: ".render") }
    private static let lock = NSLock()

    static func running() -> String? {
        guard let line = (try? String(contentsOf: jobFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, let pid = Int32(parts[0]), kill(pid, 0) == 0 else { return nil }
        return parts[1]
    }

    struct Engine {
        let python: URL, script: URL, environment: [String: String]
    }

    static func engine(_ runtime: HermesRuntime = .resolve()) throws -> Engine {
        let home = runtime.dataRoot.appending(path: "studio")
        let python = home.appending(path: "tts-venv/bin/python")
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: python.path),
              fm.isExecutableFile(atPath: home.appending(path: "venv/bin/mflux-generate-flux2").path),
              fm.fileExists(atPath: home.appending(path: "models/flux2-klein-4b-q8").path),
              fm.fileExists(atPath: home.appending(path: "models/qwen3-tts-1.7B-Base-8bit").path) else {
            throw Failure("студия на Маке не установлена — scripts/studio-setup.sh (модели ~14 ГБ)")
        }
        guard let script = runtime.plugins["vera-mac"]?.appending(path: "hands/studio.py"),
              fm.fileExists(atPath: script.path) else { throw Failure("в коробке нет движка студии (vera-mac/hands/studio.py)") }
        guard let ffmpeg = VideoHands.ffmpeg(runtime) else { throw Failure("ffmpeg нет в коробке Веры") }
        // Nothing inherited: the owner's HOME (his Movies folder, and the Google sign-in Antigravity keeps in his keychain), the studio's own Python, offline models.
        let env = ["HOME": fm.homeDirectoryForCurrentUser.path, "PATH": "/usr/bin:/bin",
                   "STUDIO_HOME": home.path, "STUDIO_FFMPEG": ffmpeg.path,
                   "STUDIO_VERA": Bundle.main.executablePath ?? CommandLine.arguments[0], "HF_HOME": home.appending(path: "hf").path,
                   // The painter `google`: Antigravity CLI, put in Vera's data by scripts/antigravity-setup.sh.
                   "STUDIO_AGY": runtime.dataRoot.appending(path: "antigravity/bin/agy").path,
                   "HF_HUB_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1", "PYTHONDONTWRITEBYTECODE": "1"]
        return Engine(python: python, script: script, environment: env)
    }

    /// A hero's id or a project's name: letters, digits, «-», «_»; never a path.
    static func name(_ raw: String) throws -> String {
        let s = raw.trimmingCharacters(in: .whitespaces)
        let ok = !s.isEmpty && s.count <= 60 && !s.hasPrefix(".") && !s.hasPrefix("-")
            && s.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }
        guard ok else { throw Failure("имя «\(raw)» — только буквы, цифры, «-» и «_», до 60 знаков") }
        return s
    }

    private static func write(_ value: JSONValue, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        try enc.encode(value).write(to: url, options: .atomic)
    }

    private static func read(_ url: URL) -> [String: JSONValue]? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }?.object
    }

    // MARK: Actions

    static func heroList() -> String {
        let ids = ((try? FileManager.default.contentsOfDirectory(atPath: heroes.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        let lines = ids.compactMap { id -> String? in
            guard let h = read(heroes.appending(path: "\(id)/hero.json")) else { return nil }
            let fm = FileManager.default
            let drawn = fm.fileExists(atPath: heroes.appending(path: "\(id)/look.png").path)
            let voiced = fm.fileExists(atPath: heroes.appending(path: "\(id)/voice.wav").path)
            let note = !drawn ? " (не готов)" : voiced ? "" : " (без голоса)"
            let style = h["style"]?.string.map { " · стиль: \($0)" } ?? ""
            return "\(id) — \(h["name"]?.string ?? id)\(note): \(h["look"]?.string ?? "")\(style)"
        }
        return lines.isEmpty ? "Героев пока нет — заведи hero." : "Герои (id — имя: внешность):\n" + lines.joined(separator: "\n")
    }

    /// Creates or updates a hero, then draws and voices whatever changed (minutes the first time). Its preview —
    /// the sheet with the voice — goes to `готовые/герой-<id>.mp4`, for `mac_video send`.
    static func hero(_ spec: [String: JSONValue]) throws -> String {
        let id = try name(spec["id"]?.string ?? "")
        let dir = heroes.appending(path: id)
        var merged = read(dir.appending(path: "hero.json")) ?? [:]
        for key in ["name", "look", "style", "painter", "voice", "ref_line", "look_seed", "voice_seed"] { if let v = spec[key] { merged[key] = v } }
        merged["id"] = .string(id)
        let e = try engine()
        try write(.object(merged), to: dir.appending(path: "hero.json"))
        let out = try run(e, ["hero", dir.path], log: dir.appending(path: "hero.log"))
        // The show: the sheet under the voice (mp4), or the sheet alone (png) for a hero without a voice.
        let fm = FileManager.default
        let voiced = fm.fileExists(atPath: dir.appending(path: "preview.mp4").path)
        let preview = VideoHands.ready.appending(path: "герой-\(id)." + (voiced ? "mp4" : "png"))
        for ext in ["mp4", "png"] { try? fm.removeItem(at: VideoHands.ready.appending(path: "герой-\(id).\(ext)")) }
        try? fm.copyItem(at: dir.appending(path: voiced ? "preview.mp4" : "look.png"), to: preview)
        return "герой \(id): \(out). Показ (\(voiced ? "лист и голос" : "лист")): готовые/\(preview.lastPathComponent)"
    }

    /// Starts the short in the background and answers at once: a short takes minutes (about a minute a picture).
    static func render(_ raw: String, project: JSONValue) throws -> String {
        let n = try name(raw)
        guard let shots = project.object?["shots"]?.array, !shots.isEmpty else { throw Failure("в project нет shots") }
        try short(n, project: project, kind: "render")
        return "начал «\(n)»: планов \(shots.count), около \(max(1, shots.count)) мин (новые картинки ~1 мин, голос ~20 с на реплику; "
            + "неизменённое берётся готовым). Спрашивай status \(n); готовый — готовые/\(n).mp4."
    }

    /// An animated short in Vera's look, «Линия»: no pictures are drawn by a model — the page `line.js` draws every frame.
    static func anim(_ raw: String, project: JSONValue) throws -> String {
        let n = try name(raw)
        guard let scenes = project.object?["scenes"]?.array, !scenes.isEmpty else { throw Failure("в project нет scenes") }
        try short(n, project: project, kind: "anim")
        return "начал «\(n)»: сцен \(scenes.count), новая фраза ~20 с, анимация ~2 мин; неизменённые фразы берутся готовыми. "
            + "Спрашивай status \(n); готовый — готовые/\(n).mp4."
    }

    /// One short in the background: `project.json` → the engine → `готовые/<name>.mp4`.
    private static func short(_ n: String, project: JSONValue, kind: String) throws {
        let e = try engine()
        lock.lock(); defer { lock.unlock() }
        if let busy = running() { throw Failure("студия занята: идёт «\(busy)» — status \(busy)") }
        let dir = folder.appending(path: n)
        try write(project, to: dir.appending(path: "project.json"))
        try? FileManager.default.removeItem(at: dir.appending(path: "status.json"))
        let p = Process()
        p.executableURL = e.python
        p.arguments = ["-I", e.script.path, kind, dir.path, heroes.path, VideoHands.ready.appending(path: "\(n).mp4").path]
        p.environment = e.environment
        p.standardOutput = FileHandle.nullDevice
        let log = dir.appending(path: "render.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        p.standardError = (try? FileHandle(forWritingTo: log)) ?? FileHandle.nullDevice
        try p.run()
        try "\(p.processIdentifier) \(n)".write(to: jobFile, atomically: true, encoding: .utf8)
    }

    /// A series of pictures in the background (no voice, no assembly): each one goes to the owner as soon as it is
    /// drawn — `VideoBridge` sends the files `status.json` names to the core, the plugin posts them to Telegram.
    static func pictures(_ raw: String, job: JSONValue) throws -> String {
        let n = try name(raw)
        guard let items = job.object?["items"]?.array, !items.isEmpty else { throw Failure("в pictures нет items") }
        try series(n, job: job, kind: "pictures", clean: ["png"])
        return "начал «\(n)»: картинок \(items.count), каждая ~20–60 с; каждую пришлю владельцу в Telegram, как только "
            + "нарисуется — тебе ничего отправлять не нужно. Ход — status \(n)."
    }

    /// Probes of a frame for the owner's feed (the «Лента» tab of the phone): each a 3–8 s clip — a picture in motion,
    /// a line in a voice, a caption. Each goes to the core as soon as it is made (`feed_put`); the phone takes it there.
    static func probes(_ raw: String, job: JSONValue) throws -> String {
        let n = try name(raw)
        guard let items = job.object?["items"]?.array, !items.isEmpty else { throw Failure("в probes нет items") }
        try series(n, job: job, kind: "probes", clean: ["png", "wav", "mp4"])
        return "начал «\(n)»: проб \(items.count), каждая ~30–60 с; готовые сами уходят в ленту телефона — тебе ничего "
            + "отправлять не нужно. Ход — status \(n)."
    }

    /// A background job of the engine over `студия/<name>` whose finished files `VideoBridge` delivers one by one.
    private static func series(_ n: String, job: JSONValue, kind: String, clean: Set<String>) throws {
        let e = try engine()
        lock.lock(); defer { lock.unlock() }
        if let busy = running() { throw Failure("студия занята: идёт «\(busy)» — status \(busy)") }
        let dir = folder.appending(path: n)
        let fm = FileManager.default
        // A series is drawn anew each time: old pictures under the same name would be sent again.
        for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        where clean.contains(f.pathExtension) || [".sent", "status.json"].contains(f.lastPathComponent) { try? fm.removeItem(at: f) }
        try write(job, to: dir.appending(path: "job.json"))
        let p = Process()
        p.executableURL = e.python
        p.arguments = ["-I", e.script.path, kind, dir.path, heroes.path]
        p.environment = e.environment
        p.standardOutput = FileHandle.nullDevice
        let log = dir.appending(path: "render.log")
        fm.createFile(atPath: log.path, contents: nil)
        p.standardError = (try? FileHandle(forWritingTo: log)) ?? FileHandle.nullDevice
        try p.run()
        try "\(p.processIdentifier) \(n)".write(to: jobFile, atomically: true, encoding: .utf8)
        var list = deliveries(); list.removeAll { $0 == n }; list.append(n); setDeliveries(list)
    }

    // MARK: Deliveries — series whose finished pictures still go to the owner

    private static var deliverFile: URL { folder.appending(path: ".deliver") }

    static func deliveries() -> [String] {
        ((try? String(contentsOf: deliverFile, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    static func setDeliveries(_ names: [String]) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? (names.joined(separator: "\n") + "\n").write(to: deliverFile, atomically: true, encoding: .utf8)
    }

    /// A finished file of a series: a picture (to Telegram) or a probe clip (to the feed), with what the engine said of it.
    struct Picture { let url: URL, n: Int, total: Int, caption: String, meta: [String: JSONValue] }

    /// What of a series is drawn and not yet sent, and whether the series is over (done, failed or its process gone).
    static func pending(_ name: String) -> (pictures: [Picture], over: Bool, text: String) {
        let dir = folder.appending(path: name)
        let s = read(dir.appending(path: "status.json"))
        let sent = Set(((try? String(contentsOf: dir.appending(path: ".sent"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init))
        let total = Int(s?["total"]?.number ?? 0)
        let pics = (s?["files"]?.array ?? []).compactMap { f -> Picture? in
            guard let file = f["file"]?.string, !sent.contains(file) else { return nil }
            return Picture(url: dir.appending(path: file), n: Int(f["n"]?.number ?? 0), total: total,
                           caption: f["caption"]?.string ?? "", meta: f.object ?? [:])
        }
        let state = s?["state"]?.string ?? ""
        let over = state == "done" || state == "failed" || (running() != name && s != nil && state == "running")
            || (s == nil && running() != name)
        return (pics, over, state == "failed" ? "«\(name)» не вышло: \(s?["text"]?.string ?? "")" : "")
    }

    static func markSent(_ name: String, _ file: String) {
        let f = folder.appending(path: "\(name)/.sent")
        let old = (try? String(contentsOf: f, encoding: .utf8)) ?? ""
        try? (old + file + "\n").write(to: f, atomically: true, encoding: .utf8)
    }

    static func status(_ raw: String) throws -> String {
        let n = try name(raw)
        let dir = folder.appending(path: n)
        guard let s = read(dir.appending(path: "status.json")) else {
            if running() == n { return "«\(n)»: запускается" }
            return FileManager.default.fileExists(atPath: dir.path) ? "«\(n)»: не запускался" : "проекта «\(n)» нет"
        }
        let state = s["state"]?.string ?? "?"
        let text = s["text"]?.string ?? ""
        let done = Int(s["done"]?.number ?? 0), total = Int(s["total"]?.number ?? 0)
        switch state {
        case "done" where s["files"] != nil:
            let sent = ((try? String(contentsOf: dir.appending(path: ".sent"), encoding: .utf8)) ?? "").split(separator: "\n").count
            let files = s["files"]?.array ?? []
            let whereTo = (files.first?["file"]?.string ?? "").hasSuffix(".mp4") ? "в ленту телефона" : "владельцу в Telegram"
            // Out of the finished files, not of `total`: that counts the engine's steps (a probe is a picture and a
            // clip — two), and «1 из 2» for one probe made Hermes think one was lost and make it again.
            return "«\(n)» \(text); \(whereTo) ушло \(sent) из \(files.count)" + (sent < files.count ? " — Мак досылает сам" : "")
        case "done": return "«\(n)» \(text). Показать владельцу: mac_video send \(n).mp4"
        case "failed": return "«\(n)» не вышел: \(text)"
        default:
            return running() == n ? "«\(n)» идёт: \(text) (\(done)/\(total))" : "«\(n)» оборвался на «\(text)» — запусти ещё раз, готовое возьмётся из кэша"
        }
    }

    /// What the studio does now, for the board: «name · step (done/total)», nil when idle.
    static func now() -> String? {
        guard let name = running() else { return nil }
        let s = read(folder.appending(path: "\(name)/status.json"))
        let step = s?["text"]?.string ?? "запуск"
        let done = Int(s?["done"]?.number ?? 0), total = Int(s?["total"]?.number ?? 0)
        return "\(name) · \(step)" + (total > 0 ? " (\(done)/\(total))" : "")
    }

    /// The engine to its end: stdout is its one-line answer; stderr (the models' chatter) goes to a log beside it.
    private static func run(_ e: Engine, _ args: [String], log: URL) throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = e.python
        p.arguments = ["-I", e.script.path] + args
        p.environment = e.environment
        p.standardOutput = out
        FileManager.default.createFile(atPath: log.path, contents: nil)
        p.standardError = (try? FileHandle(forWritingTo: log)) ?? FileHandle.nullDevice
        try p.run()
        let o = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let tail = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            throw Failure("студия: " + (tail.split(separator: "\n").last.map(String.init) ?? "без объяснения"))
        }
        return String(decoding: o, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
