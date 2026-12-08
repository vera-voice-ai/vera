import AppKit
import HermesBridge
import Observation
import SwiftUI
import VeraMusic

/// The board's layers: the board itself, and over it, one at a time, «Работа» (the browser, the player, the
/// conversation, «Дела»), «Настройки» (the provider, the Telegram bot, the Google map key) and «Подробности» (one panel
/// with the details of the part whose «▸» was pressed — pressing another part's «▸» rebuilds it there). The header
/// switches between them; a card's own button («⤢», «⚙», «▸») switches to its layer and opens its panel there. Each layer
/// keeps its panels and their places while another one is shown; Esc goes back to the board.
/// The board stays underneath, dimmed; the panels are glass, moved by their title, resized by their corner, closed by
/// «свернуть». A panel unfolds from its card and opens next to it; its place and size are remembered (a per-viewer
/// convenience: UserDefaults), not what was in it. Hermes opens the browser too (`mac_browser` action `layer` → «Работа»).
@MainActor @Observable
final class OverlayLayer {
    /// The layers the header switches between; `board` — no panels, the scheme itself.
    enum Layer: String, CaseIterable, Identifiable {
        case board, work, settings, details
        var id: String { rawValue }
        var title: String {
            switch self { case .board: "ДОСКА"; case .work: "РАБОТА"; case .settings: "НАСТРОЙКИ"; case .details: "ПОДРОБНОСТИ" }
        }
        /// What a layer opens when it is switched to with nothing in it yet.
        var initial: [Kind] {
            switch self { case .board: []; case .work: [.browser, .chat]; case .settings: [.provider, .gateway, .telegram]; case .details: [.detail] }
        }
    }

    enum Kind: String, CaseIterable, Identifiable {
        case browser, music, chat, cases, provider, gateway, telegram, google, detail
        var id: String { rawValue }
        var layer: Layer {
            switch self {
            case .browser, .music, .chat, .cases: .work
            case .provider, .gateway, .telegram, .google: .settings
            case .detail: .details
            }
        }
        var title: String {
            switch self {
            case .browser: "Браузер Веры"; case .music: "Музыка"; case .chat: "Разговор"; case .cases: "Дела"
            case .provider: "Провайдер · ключ и модель"; case .gateway: "Шлюз · дорога к ядру"; case .telegram: "Telegram · бот"; case .google: "Карта Google · ключ"
            case .detail: "Подробности"
            }
        }
        var icon: String {
            switch self {
            case .browser: "globe"; case .music: "music.note"; case .chat: "bubble.left.and.bubble.right"; case .cases: "tray.full"
            case .provider: "gearshape"; case .gateway: "network"; case .telegram: "paperplane"; case .google: "map"; case .detail: "info.circle"
            }
        }
        var size: CGSize {
            switch self {
            case .browser: CGSize(width: 1100, height: 760)
            case .music: CGSize(width: 640, height: 720)
            case .chat: CGSize(width: 560, height: 680)
            case .cases: CGSize(width: CasesPanel.width + 24, height: 720)
            case .provider: CGSize(width: 1000, height: 680)
            case .gateway: CGSize(width: 480, height: 480)
            case .telegram: CGSize(width: 500, height: 300)
            case .google: CGSize(width: 500, height: 300)
            case .detail: CGSize(width: 500, height: 600)
            }
        }
    }

    struct Panel: Identifiable, Equatable {
        let kind: Kind
        var frame: CGRect
        /// Folding back into its card on the board before it goes.
        var folding = false
        var id: Kind { kind }
    }

    /// Where each part's card is on the board, in window coordinates (`overlaySource`): a panel unfolds from it, folds
    /// back into it, opens over it, and the trail joins them while it is open.
    var sources: [Kind: CGRect] = [:]
    /// The layer's own place in the window.
    @ObservationIgnored var origin: CGPoint = .zero

    /// The card in the layer's coordinates.
    func source(_ k: Kind) -> CGRect? { sources[k].map { $0.offsetBy(dx: -origin.x, dy: -origin.y) } }

    /// The layer has panels (open, or kept while another layer is shown): the header can switch to it.
    func has(_ l: Layer) -> Bool { l == .board || panels.contains { $0.kind.layer == l && !$0.folding } }

    /// The layer shown now.
    private(set) var current: Layer = .board
    /// Every layer's panels, back to front; only the current layer's are shown.
    private(set) var panels: [Panel] = []
    /// The current layer's panels, back to front.
    var shown: [Panel] { panels.filter { $0.kind.layer == current } }
    /// A layer over the board is shown.
    var isOpen: Bool { current != .board }
    /// The part whose details the «Подробности» panel shows, and its colour.
    var detail: BoardPart = .hermes
    var detailColor: Color = Theme.hermes

    /// A panel's colour — its card's: ours pink, Hermes and Telegram yellow-orange, the provider grey, a part's details
    /// in that part's colour. The panel's edge and its trail are drawn in it.
    func color(_ k: Kind) -> Color {
        switch k {
        case .browser, .music, .chat, .cases: Theme.vera
        case .provider, .gateway: Theme.config
        case .telegram: Theme.hermes
        case .google: Theme.session
        case .detail: detailColor
        }
    }
    /// The layer's own size (the board area), for placing new panels.
    var area: CGSize = CGSize(width: 1400, height: 900)

    func isOpen(_ k: Kind) -> Bool { k.layer == current && panels.contains { $0.kind == k && !$0.folding } }

    /// The header's switch: to a layer (its panels as they were left, or its usual ones), or back to the board.
    func show(_ l: Layer) {
        current = l
        if l != .board, !panels.contains(where: { $0.kind.layer == l }) { l.initial.forEach(add) }
    }

    /// «▸» of a part: the details panel shows it, unfolding from (or its trail moving to) the button pressed.
    func showDetail(_ part: BoardPart, color: Color, from r: CGRect?) {
        if let r { sources[.detail] = r }
        detailColor = color
        if isOpen(.detail), detail == part { close(.detail); return }
        detail = part
        open(.detail)
    }

    /// Esc takes the layer away — unless the keyboard is the browser page's (there Esc is the page's own key).
    @ObservationIgnored private var escape: Any?
    func install() {
        guard escape == nil else { return }
        escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard e.keyCode == 53, !(e.window?.firstResponder is BrowserSurface.SurfaceView) else { return e }
            let used = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.isOpen else { return false }
                self.show(.board); return true
            }
            return used ? nil : e
        }
    }

    func toggle(_ k: Kind) { isOpen(k) ? close(k) : open(k) }

    /// `--snapshot-layer <kind>`: the board snapshot is drawn with this panel open (only a check of the drawing).
    nonisolated(unsafe) static var snapshotOpen: Kind?
    static func initial() -> OverlayLayer {
        let l = OverlayLayer()
        if let k = snapshotOpen { l.open(k) }
        return l
    }

    /// Switches to the panel's layer and opens it there next to the panels already open in that layer, or brings it
    /// to the front if it is open already.
    func open(_ k: Kind) {
        current = k.layer
        add(k)
    }

    private func add(_ k: Kind) {
        if let i = panels.firstIndex(where: { $0.kind == k }) { panels[i].folding = false; front(i); return }
        panels.append(Panel(kind: k, frame: savedFrame(k) ?? place(k, size: savedSize(k) ?? k.size)))
    }

    /// Folds the panel back into its card, then takes it away; the last one of a layer takes the layer back to the board.
    func close(_ k: Kind) {
        guard let i = panels.firstIndex(where: { $0.kind == k }) else { return }
        panels[i].folding = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(260))
            guard let self else { return }
            self.panels.removeAll { $0.kind == k && $0.folding }
            if self.current == k.layer, !self.panels.contains(where: { $0.kind.layer == k.layer }) { self.current = .board }
        }
    }

    func front(_ k: Kind) { if let i = panels.firstIndex(where: { $0.kind == k }) { front(i) } }
    private func front(_ i: Int) { guard i != panels.count - 1 else { return }; panels.append(panels.remove(at: i)) }

    func move(_ k: Kind, to frame: CGRect) {
        guard let i = panels.firstIndex(where: { $0.kind == k }) else { return }
        panels[i].frame = frame
    }

    func settle(_ k: Kind) {
        guard let p = panels.first(where: { $0.kind == k }) else { return }
        UserDefaults.standard.set(NSStringFromRect(p.frame), forKey: "overlay.\(k.rawValue)")
    }

    /// A new panel: its usual size (smaller when the window is), next to its card on the board — under it, to its left,
    /// right or above it, whichever covers the layer's other panels least (details: beside their button first) — and
    /// kept inside the layer; without a known card, in the middle, stepped from the last one.
    private func place(_ k: Kind, size: CGSize) -> CGRect {
        let s = CGSize(width: min(size.width, area.width - 40), height: min(size.height, area.height - 40))
        let others = panels.filter { $0.kind.layer == k.layer && $0.kind != k }
        func inside(_ r: CGRect) -> CGRect {
            CGRect(x: min(max(20, r.minX), area.width - r.width - 20), y: min(max(12, r.minY), area.height - r.height - 12),
                   width: r.width, height: r.height)
        }
        func covered(_ r: CGRect) -> CGFloat {
            others.map { $0.frame.intersection(r) }.filter { !$0.isNull }.map { $0.width * $0.height }.reduce(0, +)
        }
        var spots: [CGPoint] = []
        if let c = source(k) {
            let under = CGPoint(x: c.midX - s.width / 2, y: c.maxY + 56)
            let left = CGPoint(x: c.minX - 40 - s.width, y: c.minY - 20)
            let right = CGPoint(x: c.maxX + 40, y: c.minY - 20)
            let above = CGPoint(x: c.midX - s.width / 2, y: c.minY - 56 - s.height)
            spots = k == .detail ? [right, left, under, above] : [under, left, right, above]
        } else {
            let step = CGFloat(others.count) * 36
            spots = [CGPoint(x: (area.width - s.width) / 2 + step, y: (area.height - s.height) / 2 + step - 20)]
        }
        // The first spot that covers nothing; else the one that covers least.
        let rects = spots.map { inside(CGRect(origin: $0, size: s)) }
        return rects.first { covered($0) == 0 } ?? rects.min { covered($0) < covered($1) } ?? rects[0]
    }

    /// Where and how big the owner left the panel last time, kept inside the layer — the details excepted: they stand
    /// by the «▸» pressed, only their size is kept.
    private func savedFrame(_ k: Kind) -> CGRect? {
        guard k != .detail, let s = UserDefaults.standard.string(forKey: "overlay.\(k.rawValue)") else { return nil }
        let r = NSRectFromString(s)
        guard r.width > 300, r.height > 200 else { return nil }
        let w = min(r.width, area.width - 40), h = min(r.height, area.height - 40)
        return CGRect(x: min(max(20, r.minX), area.width - w - 20), y: min(max(12, r.minY), area.height - h - 12), width: w, height: h)
    }

    /// The size the owner gave the panel last time.
    private func savedSize(_ k: Kind) -> CGSize? {
        guard let s = UserDefaults.standard.string(forKey: "overlay.\(k.rawValue)") else { return nil }
        let r = NSRectFromString(s)
        return r.width > 300 && r.height > 200 ? r.size : nil
    }
}

/// The layer over the board: the dim, then the panels.
struct OverlayView: View {
    let layer: OverlayLayer
    let voice: VoiceModel?
    let model: BoardModel
    var phone: PhoneModel? = nil

    var body: some View {
        ZStack(alignment: .topLeading) {
            if layer.isOpen {
                // The board stays visible, pushed back — and alive: its buttons work through the dim (a card folds its
                // panel back), the wheel scrolls it, the trail follows its card.
                Rectangle().fill(Theme.background.opacity(layer.shown.allSatisfy(\.folding) ? 0 : 0.55)).ignoresSafeArea()
                    .overlay(GridGlow())
                    .allowsHitTesting(false)
                    .transition(.opacity)
                // Each open panel's light runs from its card right under the panel itself, so it stacks with it: the
                // front panel's light lies over the panels behind; the front one bright, the ones behind dimmer.
                let open = layer.shown
                let front = open.last(where: { !$0.folding })?.kind
                ForEach(open) { p in
                    ZStack {
                        if !p.folding, let card = layer.source(p.kind) {
                            Trail(beams: [Trail.Beam(card: card, panel: p.frame, color: layer.color(p.kind),
                                                     strength: p.kind == front ? 1 : 0.4)])
                                .allowsHitTesting(false)
                                .transition(.opacity)
                        }
                        GlassPanel(layer: layer, panel: p) { content(p.kind) }
                    }
                }
            }
        }
        // The layer is the whole board area even when empty: new panels are placed in it.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeOut(duration: 0.22), value: layer.panels.map(\.folding))
        .animation(.easeOut(duration: 0.22), value: layer.current)
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { if $0.width > 300, $0.height > 200 { layer.area = $0 } }
        .onGeometryChange(for: CGPoint.self, of: { $0.frame(in: .global).origin }) { layer.origin = $0 }
        .onAppear { layer.install() }
    }

    @ViewBuilder private func content(_ k: OverlayLayer.Kind) -> some View {
        switch k {
        case .browser:
            if let voice { BrowserLayerPanel(browser: voice.browser, relay: voice.browserBridge) { layer.front(.browser) } } else { EmptyView() }
        case .music:
            if let voice { MusicLayerPanel(music: voice.music) } else { EmptyView() }
        case .chat:
            if let voice { ConversationPanel(chat: voice.chat, revealed: voice.revealed) { EmptyView() }.padding(12) } else { EmptyView() }
        case .cases:
            CasesPanel(cases: model.cases, scrollable: OverlayLayer.snapshotOpen == nil).padding(12)
        case .provider:
            ProviderSetup(board: model, done: { layer.close(.provider) })
        case .gateway:
            GatewaySetup(board: model, scrollable: OverlayLayer.snapshotOpen == nil)
        case .telegram:
            TelegramSetup(model: model, done: { layer.close(.telegram) })
        case .google:
            if let phone { MapKeySetup(map: phone.trackMap, done: { layer.close(.google) }) } else { EmptyView() }
        case .detail:
            MaybeScroll(scrollable: true) { PartDetail(part: layer.detail, model: model, voice: voice).padding(10) }
        }
    }
}

/// The light between a card on the board and its open panel: the hull of the two rectangles filled from the card's
/// colour fading toward the panel, the corners joined by thin lines, the card outlined — the panel visibly grows out of it.
private struct Trail: View {
    struct Beam { let card: CGRect; let panel: CGRect; let color: Color; let strength: Double }
    let beams: [Beam]

    var body: some View {
        Canvas { g, _ in
            for b in beams {
                let c = b.card, p = b.panel, tint = b.color, s = b.strength
                // The light is the convex hull of the card's rounded frame and the panel's — one shape with straight
                // sides from each rounded corner of the card to the same corner of the panel (a sweep of many frames
                // left a wavy edge). Two frames along the way are its section there.
                func frame(_ f: CGFloat) -> (CGRect, CGFloat) {
                    (CGRect(x: c.minX + (p.minX - c.minX) * f, y: c.minY + (p.minY - c.minY) * f,
                            width: c.width + (p.width - c.width) * f, height: c.height + (p.height - c.height) * f),
                     Self.cardRadius + (Self.panelRadius - Self.cardRadius) * f)
                }
                g.fill(Self.hull(Self.outline(c, Self.cardRadius) + Self.outline(p, Self.panelRadius)),
                       with: .linearGradient(Gradient(colors: [tint.opacity(0.28 * s), tint.opacity(0.05 * s)]),
                                             startPoint: CGPoint(x: c.midX, y: c.midY), endPoint: CGPoint(x: p.midX, y: p.midY)))
                for t in [1.0 / 3, 2.0 / 3] {
                    let (r, rad) = frame(CGFloat(t))
                    g.stroke(Path(roundedRect: r, cornerRadius: rad), with: .color(tint.opacity((0.36 - 0.14 * t) * s)), lineWidth: 0.8)
                }
                // The card it came from: a thin outline, a faint tint.
                g.stroke(Path(roundedRect: c, cornerRadius: Self.cardRadius), with: .color(tint.opacity(0.8 * s)), lineWidth: 1)
                g.fill(Path(roundedRect: c, cornerRadius: Self.cardRadius), with: .color(tint.opacity(0.06 * s)))
            }
        }
    }

    static let cardRadius: CGFloat = 10, panelRadius: CGFloat = 16

    /// Points along a rounded rectangle's corners (its outline for the hull).
    static func outline(_ r: CGRect, _ radius: CGFloat) -> [CGPoint] {
        let rad = min(radius, r.width / 2, r.height / 2)
        let centers = [(CGPoint(x: r.maxX - rad, y: r.minY + rad), -CGFloat.pi / 2), (CGPoint(x: r.maxX - rad, y: r.maxY - rad), 0),
                       (CGPoint(x: r.minX + rad, y: r.maxY - rad), CGFloat.pi / 2), (CGPoint(x: r.minX + rad, y: r.minY + rad), CGFloat.pi)]
        return centers.flatMap { center, from in
            (0...8).map { i in
                let a = from + CGFloat.pi / 2 * CGFloat(i) / 8
                return CGPoint(x: center.x + rad * cos(a), y: center.y + rad * sin(a))
            }
        }
    }

    /// The convex hull of the points as a closed path (Andrew's monotone chain).
    static func hull(_ points: [CGPoint]) -> Path {
        let pts = points.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        guard pts.count > 2 else { return Path() }
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
        var lower: [CGPoint] = [], upper: [CGPoint] = []
        for p in pts {
            while lower.count >= 2, cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 { lower.removeLast() }
            lower.append(p)
        }
        for p in pts.reversed() {
            while upper.count >= 2, cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 { upper.removeLast() }
            upper.append(p)
        }
        var path = Path()
        path.addLines(Array(lower.dropLast() + upper.dropLast()))
        path.closeSubpath()
        return path
    }
}

/// A faint grid over the dimmed board — the layer reads as a layer, not as a modal sheet.
private struct GridGlow: View {
    var body: some View {
        Canvas { g, size in
            let step: CGFloat = 48
            var p = Path()
            var x: CGFloat = 0
            while x < size.width { p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height)); x += step }
            var y: CGFloat = 0
            while y < size.height { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)); y += step }
            g.stroke(p, with: .color(Theme.vera.opacity(0.05)), lineWidth: 0.5)
        }
    }
}

/// One panel: glass, a pink edge, the title bar (drag to move), «✕», the corner (drag to resize).
struct GlassPanel<Content: View>: View {
    let layer: OverlayLayer
    let panel: OverlayLayer.Panel
    @ViewBuilder let content: () -> Content
    @State private var start: CGRect?
    /// False until it has unfolded (and again while it folds back): drawn at its card's place and size.
    @State private var unfolded = OverlayLayer.snapshotOpen != nil
    private var tint: Color { layer.color(panel.kind) }

    var body: some View {
        let f = panel.frame
        let open = unfolded && !panel.folding
        // Where it comes from: its card on the board, or a slightly smaller self when the card is not known.
        let from = layer.source(panel.kind) ?? f.insetBy(dx: f.width * 0.04, dy: f.height * 0.04)
        let shown = open ? f : from
        VStack(spacing: 0) {
            titleBar
            // A part wider or taller than the panel stays at its top-left corner and is cut at the edge.
            content().frame(width: f.width, height: max(0, f.height - 36), alignment: .topLeading).clipped()
        }
        .frame(width: f.width, height: f.height)
        // The player is a long list: dark over the glass, the whole panel at once (its title too).
        .background(panel.kind == .music ? Theme.background.opacity(0.92) : .clear, in: RoundedRectangle(cornerRadius: 16))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .background(Theme.contourFill.opacity(0.78), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(tint.opacity(0.75), lineWidth: 1.2))
        .shadow(color: tint.opacity(0.25), radius: 24)
        .shadow(color: .black.opacity(0.6), radius: 30, y: 10)
        .overlay(alignment: .bottomTrailing) { resizeCorner }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .scaleEffect(x: shown.width / max(1, f.width), y: shown.height / max(1, f.height))
        .opacity(open ? 1 : 0.15)
        .position(x: shown.midX, y: shown.midY)
        .simultaneousGesture(TapGesture().onEnded { layer.front(panel.kind) })
        .onAppear { withAnimation(.spring(response: 0.5, dampingFraction: 0.82)) { unfolded = true } }
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: panel.folding)
    }

    private var titleBar: some View {
        WindowBar(icon: panel.kind.icon, title: panel.kind == .detail ? layer.detail.title : panel.kind.title, tint: tint) {
            WindowButton(expanded: true, tint: tint) { layer.close(panel.kind) }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { v in
                if start == nil { start = panel.frame; layer.front(panel.kind) }
                guard let s = start else { return }
                layer.move(panel.kind, to: s.offsetBy(dx: v.translation.width, dy: v.translation.height))
            }
            .onEnded { _ in start = nil; layer.settle(panel.kind) })
    }

    private var resizeCorner: some View {
        Image(systemName: "arrow.down.right.and.arrow.up.left").rotationEffect(.degrees(90))
            .font(.system(size: 9, weight: .bold)).foregroundStyle(tint.opacity(0.7))
            .frame(width: 22, height: 22).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in
                    if start == nil { start = panel.frame }
                    guard let s = start else { return }
                    layer.move(panel.kind, to: CGRect(x: s.minX, y: s.minY,
                                                      width: max(320, s.width + v.translation.width),
                                                      height: max(220, s.height + v.translation.height)))
                }
                .onEnded { _ in start = nil; layer.settle(panel.kind) })
            .help("Потяни — изменить размер")
    }
}

// MARK: The player

/// The player as a panel: the whole library with what plays and its controls on top — the same view as the
/// «Медиатека Веры» window.
struct MusicLayerPanel: View {
    let music: MacMusic
    var body: some View { MusicWindow(music: music) }
}

// MARK: The browser

/// Vera's browser as a panel: its tabs, the address line, back / forward / reload, and the live page (`BrowserSurface`).
/// Clicks, the wheel and typing go to the page; the window of Chromium stays as it was.
struct BrowserLayerPanel: View {
    let browser: MacBrowser
    let relay: BrowserBridge
    /// The page was pressed: this panel to the front.
    var onFront: () -> Void = {}
    @State private var screen = BrowserScreen()
    @State private var address = ""
    @FocusState private var editing: Bool
    /// The tabs in the order they appeared (Chromium lists them by last use — they would jump on every switch).
    @State private var order: [String] = []

    private var pages: [MacBrowser.Tab] {
        browser.tabs.filter { !$0.url.hasPrefix("devtools") && !$0.url.hasPrefix("chrome-extension") }
            .sorted { (order.firstIndex(of: $0.id) ?? .max) < (order.firstIndex(of: $1.id) ?? .max) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(pages) { t in
                    let on = t.id == screen.target?.id
                    let hermes = relay.hermesPages.contains(t.id)
                    Button { Task { await screen.show(t) } } label: {
                        HStack(spacing: 4) {
                            if hermes { Circle().fill(Theme.hermes).frame(width: 5, height: 5) }
                            Text(t.title.isEmpty ? t.url : t.title).font(.system(size: 10.5)).lineLimit(1)
                        }
                        .foregroundStyle(.white.opacity(on ? 0.95 : 0.6))
                        .padding(.leading, 9).padding(.trailing, on ? 21 : 9).padding(.vertical, 4).frame(maxWidth: 200)
                        .background(on ? Theme.vera.opacity(0.22) : .white.opacity(0.04), in: Capsule())
                        .overlay(Capsule().stroke(on ? Theme.vera.opacity(0.7) : .white.opacity(0.1), lineWidth: 0.8))
                    }.buttonStyle(.plain).help(hermes ? "Здесь сейчас работает Hermes" : t.url)
                    .overlay(alignment: .trailing) {
                        if on {
                            Button { Task { await screen.closeTab(t.id); await browser.refresh() } } label: {
                                Image(systemName: "xmark").font(.system(size: 7, weight: .bold)).foregroundStyle(.white.opacity(0.7))
                                    .frame(width: 14, height: 14).background(.black.opacity(0.35), in: Circle())
                            }.buttonStyle(.plain).padding(.trailing, 3).help("Закрыть вкладку")
                        }
                    }
                }
                Button { Task { await screen.newTab(); await browser.refresh(); editing = true } } label: {
                    Image(systemName: "plus").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.vera)
                        .frame(width: 22, height: 20).background(Theme.vera.opacity(0.1), in: Capsule())
                        .overlay(Capsule().stroke(Theme.vera.opacity(0.5), lineWidth: 0.8))
                }.buttonStyle(.plain).help("Новая вкладка")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.top, 8)
            HStack(spacing: 8) {
                nav("chevron.left") { screen.history(-1) }
                nav("chevron.right") { screen.history(1) }
                nav("arrow.clockwise") { screen.reload() }
                TextField("адрес или поиск", text: $address)
                    .textFieldStyle(.plain).font(.system(size: 12))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.black.opacity(0.35), in: Capsule())
                    .overlay(Capsule().stroke(Theme.vera.opacity(editing ? 0.7 : 0.25), lineWidth: 0.8))
                    .focused($editing)
                    .onSubmit { screen.navigate(address); editing = false }
                if !browser.running || pages.isEmpty {
                    CapsuleButton(text: "открыть") { Task { _ = await browser.act("open", foreground: false) } }
                }
            }
            .padding(10)
            ZStack {
                // An AppKit view draws over SwiftUI siblings: while there is no picture, the note takes its place.
                if screen.frame != nil {
                    BrowserSurface(screen: screen)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "globe").font(.system(size: 28)).foregroundStyle(Theme.vera.opacity(0.6))
                        Text(screen.problem ?? "подключаюсь к странице…").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black.opacity(0.5))
                }
            }
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { s in
                let scale = NSScreen.main?.backingScaleFactor ?? 2
                screen.castSize = CGSize(width: s.width * scale, height: s.height * scale)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding([.horizontal, .bottom], 10)
        }
        // Attach, and keep trying while there is nothing: the browser may still be starting, or its page went away.
        .task {
            screen.onPress = onFront
            while !Task.isCancelled {
                if !screen.live { await screen.show(nil) } else if screen.frame == nil { screen.nudge() }
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onDisappear { screen.stop() }
        .onChange(of: screen.url) { _, u in if !editing { address = u } }
        // Hermes opens another tab: follow the one it works in, when ours is gone.
        .onChange(of: browser.tabs.map(\.id), initial: true) { _, ids in
            order = order.filter(ids.contains) + ids.filter { !order.contains($0) }
            if let id = screen.target?.id, !ids.contains(id) { Task { await screen.show(nil) } }
        }
    }

    private func nav(_ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
                .frame(width: 24, height: 24).background(.white.opacity(0.05), in: Circle())
        }.buttonStyle(.plain)
    }
}


// MARK: Cards on the board → the layer

private struct OverlayLayerKey: EnvironmentKey { static let defaultValue: OverlayLayer? = nil }

extension EnvironmentValues {
    /// The board's second layer (nil in snapshots and in the kit): a card opens its panel there.
    var overlayLayer: OverlayLayer? {
        get { self[OverlayLayerKey.self] }
        set { self[OverlayLayerKey.self] = newValue }
    }
}

extension View {
    /// This view is the card a layer panel unfolds from.
    func overlaySource(_ kind: OverlayLayer.Kind) -> some View { modifier(OverlaySource(kind: kind)) }
}

private struct OverlaySource: ViewModifier {
    let kind: OverlayLayer.Kind
    @Environment(\.overlayLayer) private var layer
    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { r in
            if layer?.sources[kind] != r { layer?.sources[kind] = r }
        }
    }
}

/// A window's top: the part's icon and name on a lighter band with a hairline under it, its button at the right — the
/// same on a card on the board and on its panel in the layer, so the panel reads as the card unfolded.
struct WindowBar<Trailing: View>: View {
    let icon: String
    let title: String
    let tint: Color
    var height: CGFloat = 36
    @ViewBuilder let trailing: () -> Trailing
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
            Text(title).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.95))
            Spacer()
            trailing()
        }
        .padding(.horizontal, 12).frame(height: height)
        .background { Rectangle().fill(.white.opacity(0.04)) }
        .overlay(alignment: .bottom) { Rectangle().fill(tint.opacity(0.25)).frame(height: 1) }
    }
}

/// «Развернуть» on a card's bar, «свернуть» on its open panel's bar — one button, in the same corner.
struct WindowButton: View {
    let expanded: Bool
    let tint: Color
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 9.5, weight: .bold)).foregroundStyle(tint)
                .frame(width: 22, height: 22).background(tint.opacity(expanded ? 0.25 : 0.08), in: Circle())
                .overlay(Circle().stroke(tint.opacity(0.5), lineWidth: 0.8))
        }.buttonStyle(.plain).help(expanded ? "Свернуть" : "Развернуть поверх доски")
    }
}

/// A window card's «развернуть / свернуть»: its panel in the layer.
struct WindowToggle: View {
    let kind: OverlayLayer.Kind
    var tint: Color = Theme.vera
    @Environment(\.overlayLayer) private var layer
    var body: some View {
        if let layer { WindowButton(expanded: layer.isOpen(kind), tint: tint) { layer.toggle(kind) } }
    }
}
