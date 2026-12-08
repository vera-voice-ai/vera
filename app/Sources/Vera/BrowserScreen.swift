import AppKit
import Foundation
import Observation
import SwiftUI

/// Vera's browser inside Vera's own window: a live picture of one of its tabs (DevTools `Page.startScreencast`) and the
/// owner's mouse, wheel and keys sent back (`Input.dispatch…`, `Input.insertText`). The browser stays what it was —
/// Chromium with its own window, the one Hermes drives over the same port; this is a second DevTools client of the
/// same page, so Hermes and the owner see and touch one page. Nothing of the page is kept: frames are shown and dropped.
///
/// A page renders only while it is its window's front tab and the window paints. Vera launches Chromium with background
/// throttling off (`MacBrowser`), so a hidden window behind Vera's full-screen one keeps sending frames. A tab is brought
/// to the front of Chromium's window only when it sends no frames (`nudge`): bringing it forward activates Chromium,
/// and with Vera full screen macOS would switch the owner to Chromium's Space. New tabs open in a window of their own,
/// already in front.
@MainActor @Observable
final class BrowserScreen {
    /// The page shown: a tab of Vera's browser.
    private(set) var target: MacBrowser.Tab?
    private(set) var frame: CGImage?
    /// The page's viewport in CSS pixels (from the frame's metadata) — the space input is sent in.
    private(set) var viewport = CGSize(width: 1280, height: 800)
    private(set) var problem: String?
    private(set) var url = ""
    private(set) var title = ""

    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var nextId = 1
    @ObservationIgnored private var reader: Task<Void, Never>?
    /// When the cast was (re)started and when its last frame came — a cast that stays silent is started again.
    @ObservationIgnored private var castAt = Date.distantPast
    @ObservationIgnored private var frameAt = Date.distantPast

    /// No frame for 3 s since the cast started: the tab back to the front and the cast again (Chromium may have
    /// stopped painting it — another tab came forward, the window was hidden).
    func nudge() {
        guard socket != nil, Date().timeIntervalSince(max(castAt, frameAt)) > 1.5 else { return }
        send("Page.bringToFront")
        MacBrowser.keepHidden()
        send("Page.stopScreencast")
        startCast()
        castAt = Date()
    }

    var connected: Bool { socket != nil && frame != nil }
    /// A page is attached (frames may still be on their way).
    var live: Bool { socket != nil }

    /// Shows `tab` (or the first page of the browser); reconnects when it is another one.
    func show(_ tab: MacBrowser.Tab?) async {
        let pages = await MacBrowser.pages() ?? []
        guard let pick = tab ?? pages.first(where: { !$0.url.hasPrefix("devtools") && !$0.url.hasPrefix("chrome-extension") }) else {
            stop(); problem = "в браузере Веры нет открытых вкладок — кнопка «открыть»"; return
        }
        if pick.id == target?.id, socket != nil { return }
        stop()
        target = pick; url = pick.url; title = pick.title; problem = nil
        guard let ws = await Self.socketURL(pick.id) else { problem = "страница не отвечает"; return }
        let task = URLSession.shared.webSocketTask(with: ws)
        task.maximumMessageSize = 16 * 1024 * 1024
        task.resume()
        socket = task
        reader = Task { [weak self] in await self?.read(task) }
        send("Page.enable")
        // No `Page.bringToFront` here: the tab is usually already its window's front one; if it sends no frames,
        // `nudge` brings it forward (and hides Chromium again, back to Vera).
        // The page behaves as focused (a caret in its fields, focus styles) while Chromium's own window is behind Vera.
        send("Emulation.setFocusEmulationEnabled", ["enabled": true])
        startCast()
        castAt = Date()
    }

    func stop() {
        if socket != nil { send("Page.stopScreencast") }
        reader?.cancel(); reader = nil
        socket?.cancel(with: .normalClosure, reason: nil); socket = nil
        frame = nil
    }

    /// Frames as big as the panel shows them (×2 for Retina), never bigger than the page.
    var castSize = CGSize(width: 1600, height: 1000) {
        didSet { if socket != nil, abs(castSize.width - oldValue.width) > 40 || abs(castSize.height - oldValue.height) > 40 { startCast() } }
    }

    private func startCast() {
        send("Page.startScreencast", ["format": "jpeg", "quality": 72,
                                      "maxWidth": Int(castSize.width), "maxHeight": Int(castSize.height), "everyNthFrame": 1])
    }

    // MARK: The owner's hands → the page

    func navigate(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        let address = t.contains("://") ? t : t.contains(".") && !t.contains(" ") ? "https://" + t
            : "https://www.google.com/search?q=" + (t.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? t)
        send("Page.navigate", ["url": address])
    }

    /// A new tab (Google's start page by default) — shown here at once.
    func newTab(_ url: String = "https://www.google.com/") async {
        guard let r = await MacBrowser.cdpBrowser("Target.createTarget", ["url": url, "newWindow": true, "background": true]),
              let id = (r["result"] as? [String: Any])?["targetId"] as? String else { problem = "вкладка не открылась"; return }
        try? await Task.sleep(for: .milliseconds(300))
        await show(MacBrowser.Tab(id: id, title: "", url: url))
    }

    /// Closes a tab; the next one is shown.
    func closeTab(_ id: String) async {
        _ = await MacBrowser.cdpBrowser("Target.closeTarget", ["targetId": id])
        if id == target?.id { stop(); target = nil }
        try? await Task.sleep(for: .milliseconds(300))
        await show(nil)
    }

    func history(_ step: Int) { send("Runtime.evaluate", ["expression": step < 0 ? "history.back()" : "history.forward()"]) }
    func reload() { send("Page.reload") }

    /// `type`: mousePressed / mouseReleased / mouseMoved; `at` in CSS pixels of the viewport.
    func mouse(_ type: String, at p: CGPoint, button: String = "left", clicks: Int = 1, modifiers: Int = 0) {
        send("Input.dispatchMouseEvent", ["type": type, "x": p.x, "y": p.y, "button": type == "mouseMoved" ? "none" : button,
                                          "buttons": type == "mousePressed" ? 1 : 0, "clickCount": clicks, "modifiers": modifiers])
    }

    func wheel(at p: CGPoint, dx: CGFloat, dy: CGFloat) {
        send("Input.dispatchMouseEvent", ["type": "mouseWheel", "x": p.x, "y": p.y, "deltaX": dx, "deltaY": dy])
    }

    func insert(_ text: String) { send("Input.insertText", ["text": text]) }

    /// A key that is not text: Enter, Backspace, arrows… (`code` as in the DOM, `vk` — Windows virtual key code), or a
    /// ⌘-command (`commands`: Chromium's edit commands — selectAll, copy, cut, undo, redo).
    func key(_ key: String, code: String, vk: Int, modifiers: Int = 0, commands: [String] = []) {
        var down: [String: Any] = ["type": "rawKeyDown", "key": key, "code": code, "windowsVirtualKeyCode": vk, "modifiers": modifiers]
        if !commands.isEmpty { down["commands"] = commands }
        send("Input.dispatchKeyEvent", down)
        send("Input.dispatchKeyEvent", ["type": "keyUp", "key": key, "code": code, "windowsVirtualKeyCode": vk, "modifiers": modifiers])
    }

    /// What is selected on the page (for ⌘C).
    func copySelection() {
        let id = send("Runtime.evaluate", ["expression": "String(window.getSelection())", "returnByValue": true])
        pendingCopy = id
    }
    @ObservationIgnored private var pendingCopy: Int?
    /// A press on the page (its panel comes to the front of the layer).
    @ObservationIgnored var onPress: (() -> Void)?

    // MARK: The wire

    @discardableResult
    private func send(_ method: String, _ params: [String: Any] = [:]) -> Int {
        let id = nextId; nextId += 1
        guard let socket, let data = try? JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": params]),
              let text = String(data: data, encoding: .utf8) else { return id }
        socket.send(.string(text)) { _ in }
        return id
    }

    private func read(_ task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            guard let message = try? await task.receive() else {
                if task === socket { socket = nil; frame = nil; problem = "страница закрылась" }
                return
            }
            guard case .string(let s) = message,
                  let obj = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] else { continue }
            handle(obj)
        }
    }

    private func handle(_ obj: [String: Any]) {
        if let id = obj["id"] as? Int, id == pendingCopy {
            pendingCopy = nil
            if let text = ((obj["result"] as? [String: Any])?["result"] as? [String: Any])?["value"] as? String, !text.isEmpty {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
            }
            return
        }
        guard let method = obj["method"] as? String, let params = obj["params"] as? [String: Any] else { return }
        switch method {
        case "Page.screencastFrame":
            if let sid = params["sessionId"] as? Int { send("Page.screencastFrameAck", ["sessionId": sid]) }
            if let meta = params["metadata"] as? [String: Any],
               let w = meta["deviceWidth"] as? Double, let h = meta["deviceHeight"] as? Double, w > 0, h > 0 {
                viewport = CGSize(width: w, height: h)
            }
            if let b64 = params["data"] as? String, let data = Data(base64Encoded: b64),
               let src = CGImageSourceCreateWithData(data as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                frame = img
                frameAt = Date()
            }
        case "Page.frameNavigated":
            if let f = params["frame"] as? [String: Any], f["parentId"] == nil, let u = f["url"] as? String { url = u }
        case "Page.loadEventFired":
            Task { if let id = target?.id, let t = await MacBrowser.pages()?.first(where: { $0.id == id }) { title = t.title; url = t.url } }
        default: break
        }
    }

    /// The page's own DevTools socket (`/json/list` → `webSocketDebuggerUrl`).
    nonisolated static func socketURL(_ id: String) async -> URL? {
        guard let url = URL(string: MacBrowser.endpoint + "/json/list"),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return list.first { ($0["id"] as? String) == id }.flatMap { ($0["webSocketDebuggerUrl"] as? String).flatMap(URL.init(string:)) }
    }
}

/// The surface the page is drawn on: an AppKit view, so it gets what SwiftUI does not give a view — the mouse's press,
/// drag and release, the wheel, and the keyboard as keys and text. Points are mapped from the view onto the page's
/// viewport (the picture is fitted, letterboxed when the shapes differ).
struct BrowserSurface: NSViewRepresentable {
    let screen: BrowserScreen

    func makeNSView(context: Context) -> SurfaceView { SurfaceView(screen: screen) }

    func updateNSView(_ view: SurfaceView, context: Context) {
        view.layer?.contents = screen.frame
        view.viewport = screen.viewport
    }

    final class SurfaceView: NSView {
        let screen: BrowserScreen
        var viewport = CGSize(width: 1280, height: 800)
        private var lastMove = Date.distantPast

        init(screen: BrowserScreen) {
            self.screen = screen
            super.init(frame: .zero)
            wantsLayer = true
            layer?.contentsGravity = .resizeAspect
            layer?.backgroundColor = NSColor.black.cgColor
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
        }
        required init?(coder: NSCoder) { fatalError() }

        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var isFlipped: Bool { true }

        /// The fitted picture inside the view.
        private var picture: CGRect {
            let b = bounds
            guard viewport.width > 0, viewport.height > 0 else { return b }
            let s = min(b.width / viewport.width, b.height / viewport.height)
            let w = viewport.width * s, h = viewport.height * s
            return CGRect(x: (b.width - w) / 2, y: (b.height - h) / 2, width: w, height: h)
        }

        private func page(_ e: NSEvent) -> CGPoint {
            let p = convert(e.locationInWindow, from: nil), r = picture
            let x = (p.x - r.minX) / r.width * viewport.width, y = (p.y - r.minY) / r.height * viewport.height
            return CGPoint(x: min(max(0, x), viewport.width), y: min(max(0, y), viewport.height))
        }

        /// DevTools modifiers: Alt 1, Ctrl 2, Meta(⌘) 4, Shift 8.
        private static func mods(_ e: NSEvent) -> Int {
            let f = e.modifierFlags
            return (f.contains(.option) ? 1 : 0) | (f.contains(.control) ? 2 : 0) | (f.contains(.command) ? 4 : 0) | (f.contains(.shift) ? 8 : 0)
        }

        override func mouseDown(with e: NSEvent) {
            window?.makeFirstResponder(self)
            MainActor.assumeIsolated {
                screen.onPress?()
                screen.mouse("mousePressed", at: page(e), clicks: e.clickCount, modifiers: Self.mods(e))
            }
        }
        override func mouseUp(with e: NSEvent) {
            MainActor.assumeIsolated { screen.mouse("mouseReleased", at: page(e), clicks: e.clickCount, modifiers: Self.mods(e)) }
        }
        override func mouseDragged(with e: NSEvent) { move(e) }
        override func mouseMoved(with e: NSEvent) { move(e) }
        override func rightMouseDown(with e: NSEvent) {
            MainActor.assumeIsolated { screen.mouse("mousePressed", at: page(e), button: "right") }
        }
        override func rightMouseUp(with e: NSEvent) {
            MainActor.assumeIsolated { screen.mouse("mouseReleased", at: page(e), button: "right") }
        }

        /// At most ~30 moves a second: hover effects follow, the socket is not flooded.
        private func move(_ e: NSEvent) {
            guard Date().timeIntervalSince(lastMove) > 0.033 else { return }
            lastMove = Date()
            MainActor.assumeIsolated { screen.mouse("mouseMoved", at: page(e), modifiers: Self.mods(e)) }
        }

        override func scrollWheel(with e: NSEvent) {
            let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 40
            MainActor.assumeIsolated { screen.wheel(at: page(e), dx: -e.scrollingDeltaX * k, dy: -e.scrollingDeltaY * k) }
        }

        override func keyDown(with e: NSEvent) {
            let mods = Self.mods(e)
            let ch = e.charactersIgnoringModifiers?.lowercased() ?? ""
            MainActor.assumeIsolated {
                if e.modifierFlags.contains(.command) {
                    switch ch {
                    case "v": if let s = NSPasteboard.general.string(forType: .string) { screen.insert(s) }
                    case "c": screen.copySelection()
                    case "x": screen.copySelection(); screen.key("Delete", code: "Delete", vk: 46)
                    case "a": screen.key("a", code: "KeyA", vk: 65, modifiers: mods, commands: ["selectAll"])
                    case "z": screen.key("z", code: "KeyZ", vk: 90, modifiers: mods, commands: [e.modifierFlags.contains(.shift) ? "redo" : "undo"])
                    case "[": screen.history(-1)
                    case "]": screen.history(1)
                    case "r": screen.reload()
                    default: break
                    }
                    return
                }
                if let k = Self.special[e.keyCode] {
                    screen.key(k.key, code: k.code, vk: k.vk, modifiers: mods)
                } else if let text = e.characters, !text.isEmpty, !text.unicodeScalars.contains(where: { $0.value < 32 || (0xF700...0xF8FF).contains($0.value) }) {
                    screen.insert(text)
                }
            }
        }

        /// macOS key codes of the keys that are not text.
        private static let special: [UInt16: (key: String, code: String, vk: Int)] = [
            36: ("Enter", "Enter", 13), 76: ("Enter", "NumpadEnter", 13), 51: ("Backspace", "Backspace", 8),
            117: ("Delete", "Delete", 46), 48: ("Tab", "Tab", 9), 53: ("Escape", "Escape", 27),
            123: ("ArrowLeft", "ArrowLeft", 37), 124: ("ArrowRight", "ArrowRight", 39),
            125: ("ArrowDown", "ArrowDown", 40), 126: ("ArrowUp", "ArrowUp", 38),
            115: ("Home", "Home", 36), 119: ("End", "End", 35), 116: ("PageUp", "PageUp", 33), 121: ("PageDown", "PageDown", 34),
        ]
    }
}
