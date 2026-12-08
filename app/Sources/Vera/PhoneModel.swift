import Foundation
import HermesBridge
import Observation
import PhoneWire

/// The iPhone as the Mac's board sees it. The phone talks to the core on the server itself (docs/core-on-server.md):
/// its conversation is its own Hermes session «iPhone», its state and activity journal go to the plugin vera-phone.
/// Here: that session, watched like any channel of «Разговоры», and the phone's summary from the core
/// (`plugin.vera-phone.board`, once every 20 s). Nothing goes from the Mac to the phone.
@MainActor @Observable
final class PhoneModel {
    let chat: ChatModel
    /// Apple's map under today's path (the phone tile's «Путь»).
    let trackMap: TrackMap

    struct Summary: Equatable {
        var online = false
        var seen: Date?
        var device: String?
        var talk: (stage: String, paused: Bool)?
        var nav: PhoneNav?
        /// The activity log (self-analysis) in the core: today's lines by stream, days, newest line, the latest values.
        var today: [String: Int] = [:]
        var days = 0
        var updated: Date?
        var latest: [String] = []
        /// The phone right now, from its journal: charge (0…1), charging, network, what iOS thinks you do.
        var battery: Double?
        var charging = false
        var network: String?
        var activity: String?
        /// The day: steps and metres, steps by local hour, the path (lat, lon in time order), places visited.
        var steps = 0
        var metres = 0
        var hours: [Int] = []
        var track: [(lat: Double, lon: Double)] = []
        var visits: [(lat: Double, lon: Double)] = []
        /// The last 7 days: each day's path (oldest first) and the places visited, a place once.
        var week: [[(lat: Double, lon: Double)]] = []
        var weekVisits: [(lat: Double, lon: Double)] = []
        /// The phone's memory (its device journal, `storage`): Vera's app data, of it the music, free on the phone.
        var storage: (app: Int64, music: Int64, free: Int64, at: Date)?
        var loaded = false

        static func == (a: Summary, b: Summary) -> Bool {
            a.online == b.online && a.seen == b.seen && a.device == b.device && a.talk?.stage == b.talk?.stage
                && a.talk?.paused == b.talk?.paused && a.nav == b.nav && a.today == b.today && a.days == b.days
                && a.updated == b.updated && a.latest == b.latest && a.storage?.at == b.storage?.at && a.loaded == b.loaded
                && a.battery == b.battery && a.charging == b.charging && a.network == b.network && a.activity == b.activity
                && a.steps == b.steps && a.metres == b.metres && a.hours == b.hours && a.track.count == b.track.count
                && a.track.last?.lat == b.track.last?.lat && a.visits.count == b.visits.count
                && a.week.map(\.count) == b.week.map(\.count) && a.weekVisits.count == b.weekVisits.count
        }
    }

    private(set) var summary = Summary()
    /// Vera's downloaded music mirrored to the phone (scripts/phone-music-sync.sh): tracks in the mirror, last transfer.
    private(set) var musicMirror: (tracks: Int, synced: Date?) = (0, nil)

    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var wasConnected = false

    init(board: BoardModel) {
        self.chat = ChatModel(board: board, pinnedStore: board.runtime.dataRoot.appending(path: "phone-session.json"), lane: .phone)
        self.trackMap = TrackMap(dataRoot: board.runtime.dataRoot)
    }

    var board: BoardModel { chat.board }

    func start() {
        readMusicMirror()
        watch()
        attachIfNeeded()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    /// The phone's session follows the gateway like the MacBook one: opened once connected, re-attached after a reconnect.
    private func attachIfNeeded() {
        let now = board.gatewayState == .connected
        defer { wasConnected = now }
        guard now, !wasConnected else { return }
        Task { if chat.sessionId == nil { await chat.openPinned() } else { await chat.reattach() } }
    }

    private func watch() {
        withObservationTracking { _ = board.gatewayState } onChange: { [weak self] in
            Task { @MainActor in self?.attachIfNeeded(); self?.watch() }
        }
    }

    private func refresh() async {
        readMusicMirror()
        guard board.gatewayState == .connected,
              let r = try? await board.quietCall("plugin.vera-phone.board",
                                                ["tz_offset": .number(Double(TimeZone.current.secondsFromGMT()))], timeout: .seconds(10)), r["ok"]?.bool == true else { return }
        var s = Summary(loaded: true)
        s.online = r["online"]?.bool ?? false
        s.seen = r["seen"]?.number.map(Date.init(timeIntervalSince1970:))
        s.device = r["device"]?.string
        if let t = r["talk"], let stage = t["stage"]?.string { s.talk = (stage, t["paused"]?.bool ?? false) }
        if let n = r["nav"], let data = try? JSONEncoder().encode(n) { s.nav = try? JSONDecoder().decode(PhoneNav.self, from: data) }
        if let d = r["diary"] {
            for (k, v) in d["today"]?.object ?? [:] { s.today[k] = v.number.map { Int($0) } ?? 0 }
            s.days = d["days"]?.number.map { Int($0) } ?? 0
            s.updated = d["updated"]?.number.map(Date.init(timeIntervalSince1970:))
            s.latest = Self.latest(d)
            s.battery = d["battery"]?.number
            s.charging = d["power"]?.string == "заряжается"
            s.network = d["network"]?.string
            s.activity = d["activity"]?.string
            s.steps = Int(d["steps"]?.number ?? 0)
            s.metres = Int(d["metres"]?.number ?? 0)
            s.hours = d["hours"]?.array?.map { Int($0.number ?? 0) } ?? []
            func points(_ v: JSONValue?) -> [(lat: Double, lon: Double)] {
                (v?.array ?? []).compactMap { p in
                    guard let a = p.array, a.count == 2, let la = a[0].number, let lo = a[1].number else { return nil }
                    return (la, lo)
                }
            }
            s.track = points(d["track"])
            s.visits = points(d["visits"])
            s.week = (d["week"]?.array ?? []).map { points($0["track"]) }
            s.weekVisits = points(d["week_visits"])
            var quick = PhoneQuickJournal.Counts()
            for (k, v) in d["quick"]?.object ?? [:] {
                let n = v.number.map { Int($0) } ?? 0
                if let c = QuickCommand(rawValue: k) { quick.commands[c] = n } else { quick.misses += n }
            }
            PhoneQuickJournal.counts = quick
        }
        if let st = r["storage"] {
            func n(_ k: String) -> Int64 { Int64(st[k]?.number ?? 0) }
            s.storage = (n("app"), n("music"), n("free"), Date(timeIntervalSince1970: st["t"]?.number ?? 0))
        }
        // The phone reported to the core since the last look: a dot on the iPhone ↔ core line.
        if let seen = s.seen, seen != summary.seen, summary.loaded { board.noteFlow(.phoneToCore) }
        if s != summary { summary = s }
        trackMap.update(day: s.track + s.visits, week: s.week.flatMap { $0 } + s.weekVisits)
    }

    /// The newest values in the log: what the phone thought you did, its charge and network.
    private static func latest(_ d: JSONValue) -> [String] {
        var out: [String] = []
        let names = ["automotive": "ехал", "cycling": "велосипед", "running": "бежал", "walking": "шёл", "stationary": "стоял"]
        if let k = d["activity"]?.string, let n = names[k] { out.append(n) }
        if let b = d["battery"]?.number, b >= 0 { out.append("\(Int(b * 100))%\(d["power"]?.string == "заряжается" ? " ⚡" : "")") }
        if let n = d["network"]?.string { out.append(n) }
        return out
    }

    private func readMusicMirror() {
        let url = board.runtime.dataRoot.appending(path: "phone-music.json")
        let o = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        musicMirror = ((o?["tracks"] as? Int) ?? 0, (o?["synced"] as? Double).map { Date(timeIntervalSince1970: $0) })
    }
}
