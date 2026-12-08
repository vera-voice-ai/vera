import Foundation
import HermesBridge
import Observation
import PhoneWire

/// The phone's only road to Vera — the core on the server (docs/core-on-server.md, stage 5): Hermes' gateway at
/// `wss://<core host>/api/ws`, behind Cloudflare Access (the phone's service token) and Hermes' own session token, both
/// typed by the owner in Settings. The same Hermes session as always — «iPhone» (its title is its key). Phrases,
/// answers, the turn's state and what Hermes does in this session come this way; the phone's state (its conversation,
/// its navigator — a heartbeat every minute) and its activity journal go the same way, to the plugin vera-phone.
/// Nothing is decided here: the phone is a sensor, Hermes is the brain.
@MainActor @Observable
final class DirectCore {
    enum Phase: Equatable { case off, connecting, online, offline(String) }

    private(set) var phase: Phase = .off
    private(set) var items: [PhoneItem] = []
    private(set) var state = PhoneState(connected: false, running: false, thinking: nil)
    private(set) var hermes: PhoneHermes?
    /// How long the gateway takes to answer a call, ms (the last `runtime.describe` / ping).
    private(set) var rttMs: Int?
    /// When the core last sent something (the board's flow dots).
    private(set) var receivedAt: Date?
    /// The journal's last piece the core took, and how much went this run of the app (the scheme shows it).
    private(set) var journalAt: Date?
    private(set) var journalBytes = 0
    /// The phone's name for the core's board.
    @ObservationIgnored var device = "iPhone"
    @ObservationIgnored private var talk: (stage: String, paused: Bool)?
    @ObservationIgnored private var nav: PhoneNav?
    @ObservationIgnored private var journalBusy = false
    @ObservationIgnored private var beatAt: Date?
    @ObservationIgnored var onItems: (([PhoneItem]) -> Void)?
    /// Hermes' phone tools (plugin vera-phone): a request for the navigator or the player → (ok, a short sentence).
    @ObservationIgnored var onNavigate: (@MainActor (PhoneNavCommand) async -> (Bool, String))?
    @ObservationIgnored var onMusic: (@MainActor (PhoneMusicCommand) async -> (Bool, String))?
    /// When the phone last took Hermes' requests (its heartbeat for the tools) — the scheme shows it.
    private(set) var commandsAt: Date?

    @ObservationIgnored private let client = GatewayClient()
    /// A side connection for Hermes' requests: its long poll (`take`) would hold the conversation's calls, which a
    /// connection runs one by one.
    @ObservationIgnored private let commands = GatewayClient()
    @ObservationIgnored private var commandLoop: Task<Void, Never>?
    @ObservationIgnored private var transcript = ChatTranscript()
    @ObservationIgnored private var pulse = PulseState()
    @ObservationIgnored private var sessionId: String?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var listener: Task<Void, Never>?
    static let tail = 40
    static let title = "iPhone"
    static let pinnedKey = "vera.core.phoneSession"

    var online: Bool { phase == .online }

    /// The core's address: typed in Settings, else the build's own (`VERA_CORE_HOST` in phone/Local.xcconfig →
    /// Info.plist `VeraCoreHost`).
    static var host: String? {
        if let h = Keychain.coreHost?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty { return h }
        let built = (Bundle.main.object(forInfoDictionaryKey: "VeraCoreHost") as? String)?.trimmingCharacters(in: .whitespaces)
        return built?.isEmpty == false && built?.contains("$") == false ? built : nil
    }

    /// Everything the road needs is on this phone: the core's address, Hermes' token, the Access service token.
    static var configured: Bool {
        host != nil && Keychain.coreToken?.isEmpty == false
            && Keychain.accessId?.isEmpty == false && Keychain.accessSecret?.isEmpty == false
    }

    func start() {
        guard loop == nil, Self.configured else { return }
        loop = Task { [weak self] in await self?.run() }
        commandLoop = Task { [weak self] in await self?.runCommands() }
    }

    func stop() {
        loop?.cancel(); loop = nil
        commandLoop?.cancel(); commandLoop = nil
        listener?.cancel(); listener = nil
        Task { await client.disconnect(reason: "выключено"); await commands.disconnect(reason: "выключено") }
        // The bulk road too: after a change of network (Wi-Fi → cellular) its socket is dead, and a clip's chunks
        // would wait out their timeouts on it instead of opening a new one.
        bulkOpen = false
        Task { await bulk.disconnect(reason: "выключено") }
        phase = .off
        state = PhoneState(connected: false, running: false, thinking: nil)
    }

    /// The URL with Hermes' token; never shown or logged.
    private static func url(host: String, token: String) -> URL? {
        var c = URLComponents()
        c.scheme = "wss"; c.host = host; c.path = "/api/ws"
        c.queryItems = [URLQueryItem(name: "token", value: token)]
        return c.url
    }

    private func run() async {
        var wait = 1.0
        while !Task.isCancelled {
            guard let host = Self.host, let token = Keychain.coreToken, let id = Keychain.accessId,
                  let secret = Keychain.accessSecret, let url = Self.url(host: host, token: token) else { phase = .off; return }
            phase = .connecting
            do {
                try await client.connect(url: url, protocols: ["hermes-gateway-v1"],
                                         headers: ["CF-Access-Client-Id": id, "CF-Access-Client-Secret": secret])
                listener?.cancel()
                listener = Task { [weak self] in
                    guard let self else { return }
                    for await frame in self.client.incoming { self.take(frame) }
                }
                let t0 = Date()
                _ = try await client.call("runtime.describe", timeout: .seconds(12))
                rttMs = Int(Date().timeIntervalSince(t0) * 1000)
                try await openSession()
                phase = .online; wait = 1
                publish()
                await sendState()
                Task { await syncJournal() }
                // Stay while the line holds: a call every 20 s measures it and notices a dead socket; every minute the
                // phone's state (its heartbeat for the board) and the journal's new lines.
                var tick = 0
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(20))
                    let t = Date()
                    _ = try await client.call("runtime.describe", timeout: .seconds(10))
                    rttMs = Int(Date().timeIntervalSince(t) * 1000)
                    tick += 1
                    if tick % 3 == 0 { await sendState(); Task { await syncJournal() } }
                }
            } catch {
                await client.disconnect(reason: "нет связи с ядром")
                phase = .offline(Self.reason(error))
                state = PhoneState(connected: false, running: false, thinking: nil)
                try? await Task.sleep(for: .seconds(wait))
                wait = min(wait * 2, 30)
            }
        }
    }

    /// Hermes' requests for this phone: a long poll on the side connection; each request is done here and answered
    /// (`done`) on the main one, while the poll goes on.
    private func runCommands() async {
        var wait = 1.0
        while !Task.isCancelled {
            guard let host = Self.host, let token = Keychain.coreToken, let id = Keychain.accessId,
                  let secret = Keychain.accessSecret, let url = Self.url(host: host, token: token) else { return }
            do {
                try await commands.connect(url: url, protocols: ["hermes-gateway-v1"],
                                           headers: ["CF-Access-Client-Id": id, "CF-Access-Client-Secret": secret])
                wait = 1
                while !Task.isCancelled {
                    let r = try await commands.call("plugin.vera-phone.take", params: .object(["wait": .number(15)]),
                                                    timeout: .seconds(30))
                    commandsAt = Date()
                    for c in r["commands"]?.array ?? [] { Task { await self.perform(c) } }
                }
            } catch {
                await commands.disconnect(reason: "нет связи с ядром")
                try? await Task.sleep(for: .seconds(wait))
                wait = min(wait * 2, 30)
            }
        }
    }

    private func perform(_ c: JSONValue) async {
        guard let id = c["id"]?.string, let action = c["action"]?.string else { return }
        let (ok, text): (Bool, String)
        if action.hasPrefix("music.") {
            let m = PhoneMusicCommand(id: id, action: String(action.dropFirst(6)), query: c["query"]?.string)
            (ok, text) = await onMusic?(m) ?? (false, "плеер телефона не готов")
        } else {
            let n = PhoneNavCommand(id: id, action: action, destination: c["destination"]?.string, start: c["start"]?.bool ?? false)
            (ok, text) = await onNavigate?(n) ?? (false, "навигатор телефона не готов")
        }
        let params: JSONValue = .object(["id": .string(id), "ok": .bool(ok), "text": .string(text)])
        if (try? await client.call("plugin.vera-phone.done", params: params, timeout: .seconds(10))) == nil {
            _ = try? await commands.call("plugin.vera-phone.done", params: params, timeout: .seconds(10))
        }
    }

    /// The music plugin on the core (vera-music): `collection`, `like`, `album_request`. Nil when offline or on an error —
    /// the caller keeps what it has.
    func music(_ method: String, _ params: [String: JSONValue] = [:]) async -> JSONValue? {
        guard online else { return nil }
        return try? await client.call("plugin.vera-music." + method, params: .object(params), timeout: .seconds(30))
    }

    /// A third connection for bulk calls (the feed's clips, chunk by chunk): on the main one they would hold up the
    /// conversation, whose calls a connection runs one at a time. Opened when first needed, again after a failure.
    @ObservationIgnored private let bulk = GatewayClient()
    @ObservationIgnored private var bulkOpen = false

    func bulkCall(_ method: String, _ params: [String: JSONValue] = [:], timeout: Duration = .seconds(60)) async -> JSONValue? {
        // Right after launch (or coming back from the background) the main connection is still being made: wait for it
        // a little instead of answering «no connection» to a screen opened in that second.
        for _ in 0..<40 where !online && DirectCore.configured {
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard online, let host = Self.host, let token = Keychain.coreToken, let id = Keychain.accessId,
              let secret = Keychain.accessSecret, let url = Self.url(host: host, token: token) else { return nil }
        for _ in 0..<2 {
            if !bulkOpen {
                do {
                    try await bulk.connect(url: url, protocols: ["hermes-gateway-v1"],
                                           headers: ["CF-Access-Client-Id": id, "CF-Access-Client-Secret": secret])
                    bulkOpen = true
                } catch { return nil }
            }
            do { return try await bulk.call(method, params: .object(params), timeout: timeout) }
            catch { bulkOpen = false; await bulk.disconnect(reason: "повтор") }
        }
        return nil
    }

    static func reason(_ error: Error) -> String {
        if let e = error as? GatewayClient.CallError { return e.description }
        return error.localizedDescription
    }

    /// The pinned «iPhone» session: resumed by its id, or created by its title (the same session the Mac kept for
    /// the phone, since a title is its key at Hermes).
    private func openSession() async throws {
        if let id = UserDefaults.standard.string(forKey: Self.pinnedKey),
           let snap = try? await client.call("session.resume", params: .object(["session_id": .string(id)]), timeout: .seconds(60)) {
            adopt(snap); return
        }
        let snap = try await client.call("session.create", params: .object([
            "source": .string("gui"), "title": .string(Self.title),
            "client": .object(["name": .string("vera-phone"), "version": .string("0.3")]),
        ]), timeout: .seconds(60))
        adopt(snap)
    }

    private func adopt(_ snapshot: JSONValue) {
        sessionId = snapshot["session_id"]?.string
        transcript.load(snapshot: snapshot)
        if let sid = sessionId { UserDefaults.standard.set(sid, forKey: Self.pinnedKey) }
    }

    private func take(_ frame: GatewayIncoming) {
        receivedAt = Date()
        switch frame {
        case .event(let type, let sid, let payload, let meta):
            if type == "plugin.vera-pulse.event", let line = Self.pulseLine(payload) {
                pulse.take([line])
                if line.session == sessionId { hermes = makeHermes() }
                return
            }
            guard let sid, sid == sessionId else { return }
            _ = transcript.apply(type: type, payload: payload, meta: meta)
            publish()
        case .request(let id, let method, let params):
            // Questions are answered on the Mac (its «Разговоры»); the phone shows that the agent waits.
            transcript.addRequest(id: id, method: method, params: params)
            publish()
        case .closed:
            Task { await client.disconnect(reason: "закрыто") }
        }
    }

    static func pulseLine(_ payload: JSONValue) -> PulseEvent? {
        guard let data = try? JSONEncoder().encode(payload) else { return nil }
        return try? JSONDecoder().decode(PulseEvent.self, from: data)
    }

    /// `done`: nil — Hermes took it; else why not.
    func say(_ text: String, done: (@MainActor (String?) -> Void)? = nil) {
        Task {
            guard let sid = sessionId, online else { done?("нет связи с ядром"); return }
            transcript.addUser(text)
            publish()
            do {
                _ = try await client.call("prompt.submit", params: .object([
                    "session_id": .string(sid), "text": .string(text), "submission_id": .string(UUID().uuidString),
                ]), timeout: .seconds(30))
                done?(nil)
            } catch {
                transcript.addError("Сообщение не отправлено: \(Self.reason(error))")
                publish()
                done?(Self.reason(error))
            }
        }
    }

    func interrupt() {
        guard let sid = sessionId, let gen = transcript.generation else { return }
        Task { _ = try? await client.call("session.interrupt", params: .object([
            "session_id": .string(sid), "execution_generation": .number(Double(gen))])) }
    }

    private func publish() {
        var out: [PhoneItem] = transcript.items.suffix(Self.tail).map { item in
            switch item.kind {
            case .user(let t): PhoneItem(id: item.id, role: .user, text: t, done: true)
            case .assistant(let t, let done): PhoneItem(id: item.id, role: .assistant, text: SpokenReply.shown(t), done: done)
            case .tool(_, let name, let preview, _, let summary, let done):
                PhoneItem(id: item.id, role: .tool, text: [name, summary ?? preview].compactMap { $0 }.joined(separator: " · "), done: done)
            case .notice(let t, _): PhoneItem(id: item.id, role: .notice, text: t, done: true)
            case .output(let t): PhoneItem(id: item.id, role: .output, text: t, done: true)
            case .error(let t): PhoneItem(id: item.id, role: .error, text: t, done: true)
            }
        }
        for (i, r) in transcript.pending.enumerated() {
            out.append(PhoneItem(id: -1 - i, role: .notice,
                                 text: "Агент ждёт ответа — ответь на Маке: \(r.description ?? r.command ?? r.method)", done: true))
        }
        state = PhoneState(connected: online, running: transcript.running, thinking: transcript.thinking)
        if out != items { items = out; onItems?(out) }
    }

    // MARK: The phone's state and journal → the core (plugin vera-phone)

    func report(talk: (stage: String, paused: Bool)) {
        self.talk = talk
        if online { Task { await sendState() } }
    }

    func report(nav: PhoneNav) {
        self.nav = nav
        if online { Task { await sendState() } }
    }

    private func sendState() async {
        var p: [String: JSONValue] = ["device": .string(device)]
        if let talk { p["talk"] = .object(["stage": .string(talk.stage), "paused": .bool(talk.paused)]) }
        if let nav, let data = try? JSONEncoder().encode(nav), let v = try? JSONDecoder().decode(JSONValue.self, from: data) { p["nav"] = v }
        _ = try? await client.call("plugin.vera-phone.state", params: .object(p), timeout: .seconds(10))
    }

    /// New bytes of every journal file (Documents/Sensors/<day>/<stream>.jsonl), whole lines, by byte offset. The offset
    /// the core holds is the truth: a file the phone has not sent yet is first asked about (an empty piece at its end),
    /// so what the core already has — copied from the Mac before 2026-11-30 — is never sent again.
    private func syncJournal() async {
        guard !journalBusy else { return }
        journalBusy = true
        defer { journalBusy = false }
        let fm = FileManager.default
        let root = SensorLog.root
        var sent = UserDefaults.standard.dictionary(forKey: Self.journalKey) as? [String: Int] ?? [:]
        defer { UserDefaults.standard.set(sent, forKey: Self.journalKey) }
        let days = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.count == 10 }.sorted()
        for day in days {
            for name in ((try? fm.contentsOfDirectory(atPath: root.appending(path: day).path)) ?? []).sorted() where name.hasSuffix(".jsonl") {
                let stream = String(name.dropLast(6)), key = "\(day)/\(stream)"
                let url = root.appending(path: day).appending(path: name)
                let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                var from = sent[key] ?? -1
                if from < 0 {
                    // Ask where the core stands: an empty piece at the phone's end.
                    guard let r = await journal(day, stream, from: size, text: "") else { return }
                    from = min(r, size); sent[key] = from
                }
                while from < size, online {
                    guard let h = try? FileHandle(forReadingFrom: url) else { break }
                    try? h.seek(toOffset: UInt64(from))
                    let chunk = (try? h.read(upToCount: Self.journalChunk)) ?? Data()
                    try? h.close()
                    // Whole lines only: the rest goes when its line is written.
                    guard let end = chunk.lastIndex(of: 0x0A) else { break }
                    let piece = chunk[chunk.startIndex...end]
                    guard let r = await journal(day, stream, from: from, text: String(decoding: piece, as: UTF8.self)) else { return }
                    if r <= from { break }
                    journalBytes += r - from; journalAt = Date()
                    from = min(r, size); sent[key] = from
                }
            }
        }
    }

    /// iOS woke the app in the background (a GPS point, a visit, a refresh): the only moments a suspended phone can
    /// tell the core it is there. A socket from before the suspension is dead even if the phase still says online —
    /// a quick call shows it, and then the line is built anew; the state and the journal go before this returns (the
    /// caller holds a background task for that long). Not more than once in 50 s while the line holds.
    func beat() async {
        guard Self.configured else { return }
        if online, let at = beatAt, Date().timeIntervalSince(at) < 50 { return }
        beatAt = Date()
        if online, (try? await client.call("runtime.describe", timeout: .seconds(6))) != nil {
            await sendState()
            await syncJournal()
            return
        }
        stop(); start()
        // run() sends the state and starts the journal on connecting; wait for both within the background time.
        for _ in 0..<40 where !online { try? await Task.sleep(for: .milliseconds(500)) }
        guard online else { return }
        await syncJournal()
        for _ in 0..<60 where journalBusy { try? await Task.sleep(for: .milliseconds(300)) }
    }

    static let journalKey = "vera.journal.sent"
    static let journalChunk = 256 * 1024

    /// The core's size of the file after this piece (on a gap — where to resend from); nil — no answer.
    private func journal(_ day: String, _ stream: String, from: Int, text: String) async -> Int? {
        guard let r = try? await client.call("plugin.vera-phone.journal", params: .object([
            "day": .string(day), "stream": .string(stream), "from": .number(Double(from)), "text": .string(text),
        ]), timeout: .seconds(30)) else { return nil }
        return r["size"]?.number.map { Int($0) }
    }

    /// What Hermes does in this session, from the pulse's live lines (as the Mac computed it for the phone).
    private func makeHermes() -> PhoneHermes {
        let sid = sessionId
        let mine = pulse.events.filter { $0.session == sid && sid != nil }
        let stats = sid.flatMap { pulse.stats.sessions[$0] }
        let now = pulse.stats.running.values.filter { $0.session == sid && sid != nil }
            .sorted { $0.since < $1.since }.map { $0.kind == "llm" ? "думает" : $0.name }
        let steps: [PhoneHermes.Step] = mine.compactMap { e in
            switch e.kind {
            case "llm.end", "llm.error": PhoneHermes.Step(kind: "llm", name: e.model ?? "модель", ms: e.durationMs, ok: e.kind == "llm.end", at: e.ts)
            case "tool.end": PhoneHermes.Step(kind: "tool", name: e.name ?? "инструмент", ms: e.durationMs, ok: e.status != "error", at: e.ts)
            case "subagent.stop": PhoneHermes.Step(kind: "subagent", name: e.name ?? "сабагент", ms: e.durationMs, ok: e.status != "error", at: e.ts)
            default: nil
            }
        }
        let last = mine.last { $0.model != nil }
        return PhoneHermes(model: last?.model ?? stats?.model, provider: last?.provider, now: now,
                           turns: stats?.turns ?? 0, llmCalls: stats?.llmCalls ?? 0, toolCalls: stats?.toolCalls ?? 0,
                           steps: Array(steps.suffix(8)))
    }
}
