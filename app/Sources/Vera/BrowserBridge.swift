import Foundation
import HermesBridge

/// Vera's browser for the core on the server (docs/core-on-server.md, stage 4). The browser itself stays on the Mac —
/// the owner's logins, the Mac's address, his eyes on the window; the server only drives it:
///   - the core's `browser.cdp_url` is 127.0.0.1:9333 on the server, where the plugin's relay listens; its connections
///     come here through the gateway connection the Mac already keeps (`plugin.vera-mac.pull`, a long poll, and
///     `…push`) and go to the browser's port on this Mac (`CDPRelay`) — no SSH port of its own, so any road to the
///     core (WebSocket through Cloudflare, or SSH) carries the browser too;
///   - `mac_browser` (open, show, hide, close, status; files to_mac, downloads, from_mac) is a request file on the server, and the Mac picks it up with
///     `plugin.vera-mac.take` every 2 s and answers with `…done`. The same call is the Mac's heartbeat: without it
///     the plugin answers at once that the Mac is away (asleep or off the network).
@MainActor @Observable
final class BrowserBridge {
    let board: BoardModel
    let browser: MacBrowser
    /// What the link to the core does now, for the browser's tile; nil when the core is on this Mac.
    private(set) var state: String?
    private(set) var lastRequest: (action: String, at: Date)?
    /// The last file carried for the core: ↑ to the Mac (a form's file), ↓ to the core (a download).
    private(set) var lastFile: (line: String, at: Date)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var relayTasks: [Task<Void, Never>] = []
    @ObservationIgnored let relay = CDPRelay(port: MacBrowser.port)
    /// The relay's own connections to the core: one waits in `pull`, the other carries `push` (the gateway runs a
    /// connection's calls in turn — on the main one a waiting pull would hold up the conversation).
    @ObservationIgnored private var pullClient: GatewayClient?
    @ObservationIgnored private var pushClient: GatewayClient?
    /// The relay's port on the core answers (the plugin listens there); its problem otherwise.
    private(set) var relayState: String?
    /// The pages (target ids) Hermes on the core is attached to now — the tile marks those tabs.
    private(set) var hermesPages: Set<String> = []
    /// Opens the browser's panel in Vera's window (the board's layer sets it).
    @ObservationIgnored var onLayer: (@MainActor () -> Void)?

    init(board: BoardModel, browser: MacBrowser) {
        self.board = board
        self.browser = browser
    }

    /// Calls in a row that got no answer — the line is called silent only when it keeps silent.
    private var takeMisses = 0
    private var pullMisses = 0

    func start() {
        guard board.coreSite == .server, task == nil else { return }
        state = "ждёт связи"
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        relayTasks = [Task { [weak self] in await self?.pullLoop() }, Task { [weak self] in await self?.pushLoop() }]
    }

    /// What Hermes' browser tools send, as soon as they send it (the call returns at once when there is something).
    private func pullLoop() async {
        while !Task.isCancelled {
            guard board.gatewayState == .connected else {
                relay.closeAll(); relayState = nil
                await pullClient?.disconnect(); pullClient = nil
                try? await Task.sleep(for: .seconds(2)); continue
            }
            do {
                if pullClient == nil { pullClient = try await board.sideConnection() }
                let r = try await pullClient!.call("plugin.vera-mac.pull", params: .object(["wait": .number(15)]), timeout: .seconds(30))
                pullMisses = 0
                if r["listening"]?.bool == true { relayState = nil }
                else { relayState = r["error"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? "порт браузера на ядре не открыт" }
                relay.apply(r["items"]?.array ?? [])
            } catch {
                // One dropped call (the gateway restarting, a long poll cut) is not «the core is silent»: only twice in a row.
                pullMisses += 1
                if pullMisses >= 2 { relayState = "не отвечает плагином vera-mac" }
                await pullClient?.disconnect(); pullClient = nil
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// What the browser answers, in order, one call at a time.
    private func pushLoop() async {
        for await _ in relay.ready {
            while case let items = relay.take(), !items.isEmpty {
                do {
                    if pushClient == nil { pushClient = try await board.sideConnection() }
                    _ = try await pushClient!.call("plugin.vera-mac.push", params: .object(["items": .array(items)]), timeout: .seconds(30))
                } catch {
                    await pushClient?.disconnect(); pushClient = nil   // these bytes are lost: the tool's connection ends
                }
            }
        }
    }

    private func tick() async {
        guard board.gatewayState == .connected else { state = "ждёт связи"; return }
        guard let reply = try? await board.quietCall("plugin.vera-mac.take", [:], timeout: .seconds(10)) else {
            takeMisses += 1
            if takeMisses >= 3 { state = "не отвечает плагином vera-mac" }
            return
        }
        takeMisses = 0
        state = relayState ?? "на связи · соединений \(relay.active)"
        let pages = relay.attachedPages
        if pages != hermesPages { hermesPages = pages }
        for request in reply["requests"]?.array ?? [] {
            guard let id = request["id"]?.string, let action = request["action"]?.string else { continue }
            lastRequest = (action, Date())
            let name = Self.safeName(request["name"]?.string ?? "")
            let (ok, text): (Bool, String)
            switch action {
            case "to_mac": (ok, text) = await receive(id: id, name: name)
            case "from_mac": (ok, text) = await send(id: id, name: name)
            case "downloads": (ok, text) = (true, downloadsLine())
            case "layer":
                // The page inside Vera's own window, over the board (the browser starts first when closed).
                if !browser.running { _ = await browser.act("open", foreground: false) }
                if let onLayer { onLayer(); (ok, text) = (true, "браузер показан в окне Веры поверх доски\(browser.running ? "" : " — но сам браузер не запустился")") }
                else { (ok, text) = (false, "окно Веры на Маке не открыто") }
            case "open", "show":
                // Hermes' own work: Chromium runs hidden; the owner sees it in the projection when he opens it himself.
                let (started, note) = await browser.act("open", foreground: false)
                (ok, text) = started ? (true, "браузер Веры работает скрыто на Маке\(note.contains("вклад") ? " · " + note : "")"
                                         + "; владелец видит его, когда сам откроет проекцию в окне Веры — если ему нужно что-то сделать на странице, скажи и предложи показать (action layer)")
                                     : (false, note)
            default: (ok, text) = await browser.act(action)
            }
            if ok, action == "to_mac" || action == "from_mac" {
                lastFile = ("\(action == "to_mac" ? "↑ на Мак" : "↓ на ядро") \(name)", Date())
            }
            _ = try? await board.quietCall("plugin.vera-mac.done",
                                           ["id": .string(id), "ok": .bool(ok), "text": .string(text)])
        }
    }

    // MARK: Files — a form's file comes here (uploads), a download goes to the core

    static let chunk = 256 * 1024
    static let maxFile = 25 * 1024 * 1024

    /// A plain file name: no folders, not hidden.
    static func safeName(_ name: String) -> String {
        let base = (name.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
            .trimmingCharacters(in: .whitespaces)
        return base.isEmpty || base.hasPrefix(".") ? "" : String(base.prefix(200))
    }

    /// The core's file, chunk by chunk, into the browser's `uploads/`; the answer is its path for `upload_file`.
    private func receive(id: String, name: String) async -> (Bool, String) {
        guard !name.isEmpty else { return (false, "нет имени файла") }
        var data = Data()
        while data.count <= Self.maxFile {
            guard let r = try? await board.quietCall("plugin.vera-mac.fetch", ["id": .string(id), "offset": .number(Double(data.count))]),
                  r["ok"]?.bool == true, let b64 = r["data"]?.string, let piece = Data(base64Encoded: b64) else {
                return (false, "файл не дошёл до Мака")
            }
            data.append(piece)
            if r["last"]?.bool == true {
                let dir = browser.uploads
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let url = dir.appending(path: name)
                do { try data.write(to: url, options: .atomic) } catch { return (false, "не записался на Мак: \(error.localizedDescription)") }
                return (true, "\(url.path) — этот путь передай в upload_file")
            }
        }
        return (false, "файл больше 25 МБ")
    }

    /// A download, chunk by chunk, to the core.
    private func send(id: String, name: String) async -> (Bool, String) {
        let url = browser.downloads.appending(path: name)
        guard !name.isEmpty, let data = try? Data(contentsOf: url) else { return (false, "в загрузках браузера нет «\(name)»") }
        guard data.count <= Self.maxFile else { return (false, "файл больше 25 МБ") }
        var offset = 0
        repeat {
            let end = min(data.count, offset + Self.chunk)
            let r = try? await board.quietCall("plugin.vera-mac.put", [
                "id": .string(id), "offset": .number(Double(offset)),
                "data": .string(data[offset..<end].base64EncodedString()), "last": .bool(end == data.count)])
            guard r?["ok"]?.bool == true else { return (false, "ядро не приняло файл: \(r?["error"]?.string ?? "нет ответа")") }
            offset = end
        } while offset < data.count
        return (true, "готово")
    }

    private func downloadsLine() -> String {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = ((try? fm.contentsOfDirectory(at: browser.downloads, includingPropertiesForKeys: keys)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") && $0.pathExtension != "crdownload" }
            .compactMap { u -> (String, Int, Date)? in
                guard let v = try? u.resourceValues(forKeys: Set(keys)), let size = v.fileSize else { return nil }
                return (u.lastPathComponent, size, v.contentModificationDate ?? .distantPast)
            }
            .sorted { $0.2 > $1.2 }
        guard !files.isEmpty else { return "браузер Веры ещё ничего не скачал" }
        let f = DateFormatter(); f.dateFormat = "dd.MM HH:mm"
        return "скачано браузером Веры: " + files.prefix(20).map {
            "\($0.0) (\($0.1 >= 1 << 20 ? String(format: "%.1f МБ", Double($0.1) / 1048576) : "\(max(1, $0.1 / 1024)) КБ"), \(f.string(from: $0.2)))"
        }.joined(separator: "; ")
    }
}
