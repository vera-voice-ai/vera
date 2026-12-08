import Foundation
import Network
import Observation
import PhoneWire
import Security
import UIKit

/// The phone's line to Vera: straight to the core on the server (docs/core-on-server.md) — Hermes' gateway behind
/// Cloudflare Access, see `DirectCore`. No Mac in between: the conversation, the phone's state and its activity journal
/// all go there. What the screens need of the line lives here. Nothing is decided here — the phone is a sensor.
@MainActor @Observable
final class Link {
    enum Phase: Equatable { case unconfigured, connecting, online, offline(String) }

    let direct = DirectCore()
    private(set) var items: [PhoneItem] = []
    /// When something last went each way — the board's flow dots.
    private(set) var sentAt: Date?
    var receivedAt: Date? { direct.receivedAt }
    /// Every new tail of the session (the conversation speaks the answers from it).
    @ObservationIgnored var onItems: (([PhoneItem]) -> Void)?

    /// The phone's network: when it comes back or changes (Wi-Fi ↔ cellular), the line is rebuilt at once.
    @ObservationIgnored private let path = NWPathMonitor()
    @ObservationIgnored private var lastPath: (ok: Bool, wifi: Bool, cell: Bool)?

    init(device: String) {
        direct.device = device
        Keychain.forgetMacDoor()
        direct.onItems = { [weak self] list in
            guard let self else { return }
            self.items = list
            self.onItems?(list)
        }
        path.pathUpdateHandler = { [weak self] p in
            let now = (ok: p.status == .satisfied, wifi: p.usesInterfaceType(.wifi), cell: p.usesInterfaceType(.cellular))
            Task { @MainActor in self?.networkChanged(now) }
        }
        path.start(queue: DispatchQueue(label: "vera.link.path"))
        direct.start()
    }

    var phase: Phase {
        switch direct.phase {
        case .off: DirectCore.configured ? .connecting : .unconfigured
        case .connecting: .connecting
        case .online: .online
        case .offline(let why): .offline(why)
        }
    }
    var state: PhoneState { direct.state }
    var hermes: PhoneHermes? { direct.hermes }
    var rttMs: Int? { direct.rttMs }
    var problem: String? { if case .offline(let why) = direct.phase { why } else { nil } }
    var host: String? { DirectCore.host }

    private func networkChanged(_ now: (ok: Bool, wifi: Bool, cell: Bool)) {
        defer { lastPath = now }
        guard now.ok, let was = lastPath, !was.ok || was.wifi != now.wifi || was.cell != now.cell else { return }
        // The network is back or another one: a socket opened on the old one is as good as dead.
        reconnect()
    }

    func reconnect() { direct.stop(); direct.start() }

    /// The app came back to the foreground: reconnect now if the line is down.
    func wake() { if case .online = direct.phase { return }; reconnect() }

    /// `done` (on the main actor): nil — Hermes took it; else why not.
    func say(_ text: String, spoken: Bool = false, done: (@MainActor (String?) -> Void)? = nil) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { done?("пусто"); return }
        sentAt = Date()
        direct.say(t, done: done)
    }

    func interrupt() { direct.interrupt() }

    /// The app runs in the background only when iOS wakes it (the journal's GPS points and visits, a background
    /// refresh): each such moment the core hears from the phone — its state and the journal's new lines
    /// (`DirectCore.beat`) — under a background task, so iOS does not suspend it halfway. In the foreground the line's
    /// own minute does that.
    func beat() {
        guard UIApplication.shared.applicationState != .active, !beating else { return }
        beating = true
        let app = UIApplication.shared
        let task = BackgroundTask()
        task.id = app.beginBackgroundTask(withName: "vera.beat") { task.end() }
        Task {
            await direct.beat()
            beating = false
            task.end()
        }
    }

    /// The same, awaited: a background refresh task ends when this returns.
    func beatNow() async {
        guard !beating else { return }
        beating = true
        await direct.beat()
        beating = false
    }

    @ObservationIgnored private var beating = false

    /// Hermes' phone tools reach the navigator and the player this way (plugin vera-phone through the core).
    var onNavigate: (@MainActor (PhoneNavCommand) async -> (Bool, String))? {
        get { direct.onNavigate } set { direct.onNavigate = newValue }
    }
    var onMusic: (@MainActor (PhoneMusicCommand) async -> (Bool, String))? {
        get { direct.onMusic } set { direct.onMusic = newValue }
    }
    var commandsAt: Date? { direct.commandsAt }

    /// What the conversation and the navigator do now — for the core (the Mac's board, `phone_route_status`).
    func report(talk stage: String, paused: Bool) { direct.report(talk: (stage, paused)) }
    func report(nav: PhoneNav) { direct.report(nav: nav) }
}

/// The phone's secrets and the core's address live in the Keychain, this device only.
enum Keychain {
    private static let service = "space.vera.v03.phone"

    /// The Google Maps Platform key for the navigator — entered by the owner in Settings, never in the code.
    static var mapsKey: String? {
        get { read("mapsKey") }
        set { write("mapsKey", newValue) }
    }
    /// The core on the server (docs/core-on-server.md): its address (else the build's `VERA_CORE_HOST`), Hermes' session
    /// token and the Cloudflare Access service token of this phone — all typed by the owner in Settings.
    static var coreHost: String? { get { read("coreHost") } set { write("coreHost", newValue) } }
    static var coreToken: String? { get { read("coreToken") } set { write("coreToken", newValue) } }
    static var accessId: String? { get { read("accessId") } set { write("accessId", newValue) } }
    static var accessSecret: String? { get { read("accessSecret") } set { write("accessSecret", newValue) } }

    /// Left from the Mac's door (gone 2026-11-30): its pairing token and address.
    static func forgetMacDoor() { write("token", nil); write("url", nil) }

    private static func read(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: key, kSecReturnData as String: true]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    private static func write(_ key: String, _ value: String?) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
        guard let value else { return }
        var add = q
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// A background task's id, ended once (by the work or by iOS' expiry, whichever comes first).
@MainActor
final class BackgroundTask {
    var id: UIBackgroundTaskIdentifier = .invalid
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// True exactly once, from any thread.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func first() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}
