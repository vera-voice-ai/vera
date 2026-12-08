import GoogleNavigation
import MapKit
import SwiftUI
import UIKit

/// The navigator's screen, like Google Maps: «Куда едем?» on top with suggestions as you type (Google Places), and
/// while nothing is going on — home, work, favourites and recent places as big buttons; then one bottom card for the
/// route (with «без магистралей» / «без платных»), the guidance strip, the arrival or an error.
/// Touch targets are 52 pt and up: this is used on a motorbike, in gloves.
struct NavigatorScreen: View {
    @Bindable var nav: Navigator
    @FocusState private var searching: Bool
    @State private var showPlaces = false
    /// The clipboard holds something like a link (checked without reading it — iOS shows nothing) and it has not
    /// been pasted yet: the row «В буфере ссылка» under the search.
    @State private var clipboardLink = false
    @State private var pastedChange = -1
    /// A point from the map going into favourites: its name is asked first.
    @State private var naming: NavPlace?
    @State private var name = ""

    /// Nothing of ours covers Google's map: the cards (route, guidance, arrival, error) stand under the map, not on it,
    /// and what does float on top (the search, home and work) is measured — exactly that room goes to Google's padding,
    /// so its compass, recenter, speedometer and manoeuvre panel move out of the way. Only the suggestions list, while
    /// typing, lies over the map for a moment.
    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                // The map goes under the status bar; the overlay below respects the safe area.
                MapBox(view: nav.map).ignoresSafeArea(edges: .top)
                VStack(spacing: 8) {
                    VStack(spacing: 8) {
                        // While guiding Google's manoeuvre panel is on top: the search steps aside.
                        if nav.phase != .guiding { searchPill }
                        if clipboardLink, nav.phase == .idle || nav.phase == .ready || nav.phase.isFailed { pasteRow }
                        if nav.phase == .idle, nav.termsAccepted, nav.pinned == nil, nav.suggestions.isEmpty, nav.query.isEmpty { whereTo(lists: searching) }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                        nav.map.padding = UIEdgeInsets(top: h > 0 ? h + 10 : 0, left: 0, bottom: 0, right: 0)
                    }
                    if !nav.suggestions.isEmpty { resultsCard }
                    else if let p = nav.searchProblem, !nav.query.isEmpty { problemLine(p) }
                    Spacer(minLength: 0)   // empty space stays transparent, so the map gets the touches
                }
                .padding(.horizontal, 12)
                .padding(.top, 6)
            }
            if nav.phase != .idle || nav.pinned != nil {
                bottom
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
        .background(Palette.background)
        .onAppear { nav.appear() }
        .onChange(of: nav.pinned) { if nav.pinned != nil { searching = false } }
        .onAppear { checkClipboard() }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in checkClipboard() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in checkClipboard() }
        .sheet(isPresented: $showPlaces) { PlacesSheet(nav: nav, done: { showPlaces = false }) }
        .alert("Название места", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("например, Мастерская", text: $name)
            Button("В избранное") { if let p = naming { nav.places.addFavorite(p, name: name) }; naming = nil }
            Button("Отмена", role: .cancel) { naming = nil }
        }
    }

    // MARK: Search

    private var searchPill: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Palette.ink.opacity(0.5))
            TextField(nav.addingStop ? "Куда заехать по пути?" : "Куда едем?", text: $nav.query)
                .font(.system(size: 17))
                .focused($searching)
                .submitLabel(.search)
                .onSubmit { Task { await nav.search() } }
                .task(id: nav.query) {
                    // Suggestions as you type, like Google Maps: a short pause first, so not every letter is a request.
                    guard nav.query.count >= 2 else { return }
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                    await nav.search()
                }
            if searching || !nav.query.isEmpty {
                // Leaves the search: the text, the suggestions and the keyboard go.
                Button { nav.clearSearch(); searching = false } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(Palette.ink.opacity(0.4))
            } else {
                // «Мои места»: home, work, the named favourites, the recent ones.
                Button { showPlaces = true } label: {
                    Image(systemName: "list.star")
                        .font(.system(size: 19, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(Palette.vera)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .background(Capsule().fill(Palette.card.opacity(0.94)))
        .overlay(Capsule().stroke(Palette.ink.opacity(0.08)))
    }

    /// «В буфере ссылка — вставить»: iOS's own paste button (no permission prompt); a Google Maps link becomes a
    /// point, a route with stops or a search.
    private var pasteRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "link").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.vera)
            Text("В буфере ссылка — точка или маршрут Google Maps").font(.system(size: 13)).foregroundStyle(Palette.ink.opacity(0.75))
                .lineLimit(2)
            Spacer(minLength: 4)
            PasteButton(supportedContentTypes: [.url, .plainText]) { providers in
                pastedChange = UIPasteboard.general.changeCount
                Task { @MainActor in clipboardLink = false }
                guard let provider = providers.first else { return }
                // The loaders answer on a background thread: their callbacks are `@Sendable`, the navigator is
                // reached on the main actor.
                let nav = nav
                if provider.canLoadObject(ofClass: URL.self) {
                    _ = provider.loadObject(ofClass: URL.self) { @Sendable url, _ in
                        guard let url else { return }
                        Task { @MainActor in await nav.openLink(url) }
                    }
                } else {
                    _ = provider.loadObject(ofClass: String.self) { @Sendable text, _ in
                        guard let url = text.flatMap(Self.firstURL) else { return }
                        Task { @MainActor in await nav.openLink(url) }
                    }
                }
            }
            .labelStyle(.titleOnly)
            .buttonBorderShape(.capsule)
            .tint(Palette.vera)
        }
        .padding(.horizontal, 14).frame(minHeight: 52)
        .background(RoundedRectangle(cornerRadius: 13).fill(Palette.card.opacity(0.96)))
    }

    private func checkClipboard() {
        guard UIPasteboard.general.changeCount != pastedChange else { clipboardLink = false; return }
        Task { clipboardLink = await Self.clipboardHasLink() }
    }

    /// iOS answers on a background thread: the callback must not be tied to the main actor (Swift 6 stops the app
    /// on that — the crash on opening the navigator), so it is `@Sendable` and only hands the answer over.
    static func clipboardHasLink() async -> Bool {
        await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            UIPasteboard.general.detectPatterns(for: [\.probableWebURL]) { @Sendable result in
                done.resume(returning: (try? result.get())?.contains(\.probableWebURL) ?? false)
            }
        }
    }

    /// The first web link in a piece of text (the Google Maps app shares «Name\nhttps://maps.app.goo.gl/…»).
    nonisolated static func firstURL(_ text: String) -> URL? {
        let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        return d?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))?.url
    }

    /// Suggestions (Google, or Apple when Google cannot): name and address; ☆ keeps the place, long press makes it
    /// home or work.
    private var resultsCard: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(nav.suggestions.enumerated()), id: \.element.id) { index, place in
                    placeRow(place, icon: "mappin.circle")
                    if index < nav.suggestions.count - 1 { Divider().overlay(Palette.ink.opacity(0.08)) }
                }
                HStack {
                    Text("поиск: \(nav.searchSource)\(nav.searchProblem.map { " · \($0)" } ?? "")")
                        .font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.ink.opacity(0.4)).lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 16).padding(.vertical, 6)
            }
        }
        .frame(maxHeight: 420)
        .background(RoundedRectangle(cornerRadius: 13).fill(Palette.card))
    }

    private func problemLine(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.orange)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 13).fill(Palette.card))
    }

    /// One place: tap — route there; ☆ — favourite; long press — home / work / forget.
    private func placeRow(_ place: NavPlace, icon: String) -> some View {
        HStack(spacing: 12) {
            Button { nav.route(to: place) } label: {
                HStack(spacing: 12) {
                    Image(systemName: icon).font(.system(size: 20)).foregroundStyle(Palette.vera).frame(width: 26)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(place.title).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                        if let a = place.subtitle {
                            Text(a).font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.ink.opacity(0.55)).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 56).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { nav.places.toggleFavorite(place) } label: {
                Image(systemName: nav.places.isFavorite(place) ? "star.fill" : "star")
                    .font(.system(size: 18)).foregroundStyle(nav.places.isFavorite(place) ? Palette.llm : Palette.ink.opacity(0.35))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .contextMenu {
            Button("Сделать домом", systemImage: "house") { nav.places.setHome(place) }
            Button("Сделать работой", systemImage: "briefcase") { nav.places.setWork(place) }
            if nav.places.recents.contains(place) {
                Button("Убрать из недавних", systemImage: "trash", role: .destructive) { nav.places.forget(place) }
            }
        }
    }

    /// «Куда едем?» while nothing is going on: home and work as big buttons; favourites and recent places only once the
    /// search is tapped — otherwise the map stays clear.
    private func whereTo(lists: Bool) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                quick("Дом", "house.fill", nav.places.home)
                quick("Работа", "briefcase.fill", nav.places.work)
            }
            let favs = nav.places.favorites.prefix(4), recent = nav.places.recents.filter { !nav.places.isFavorite($0) }.prefix(4)
            if lists, !favs.isEmpty || !recent.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(favs), id: \.id) { placeRow($0, icon: "star.fill") }
                    ForEach(Array(recent), id: \.id) { placeRow($0, icon: "clock.arrow.circlepath") }
                }
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 13).fill(Palette.card.opacity(0.96)))
            }
        }
    }

    private func quick(_ title: String, _ icon: String, _ place: NavPlace?) -> some View {
        Button { if let place { nav.route(to: place) } } label: {
            VStack(alignment: .leading, spacing: 3) {
                Label(title, systemImage: icon).font(.system(size: 17, weight: .semibold, design: .rounded))
                Text(place?.title ?? "удерживай точку на карте или место в поиске")
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.ink.opacity(0.5)).lineLimit(2)
            }
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .padding(.horizontal, 14)
            .background(RoundedRectangle(cornerRadius: 13).fill(Palette.card.opacity(0.96)))
            .opacity(place == nil ? 0.7 : 1)
        }
        .buttonStyle(.plain)
    }

    // MARK: Bottom card, by phase

    @ViewBuilder private var bottom: some View {
        switch nav.phase {
        case .idle:
            if let p = nav.pinned { pinCard(p) }
        case .routing:
            card {
                HStack(spacing: 12) {
                    ProgressView().tint(Palette.vera)
                    Text("строю маршрут до «\(nav.destination ?? "")»…")
                        .font(.system(size: 15))
                        .foregroundStyle(Palette.ink.opacity(0.7))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
            }
        case .ready:
            if nav.addingStop, let p = nav.pinned { stopPinCard(p) } else { readyCard }
        case .guiding:
            guidingStrip
        case .arrived:
            arrivedCard
        case .failed(let why):
            failedCard(why)
        }
    }

    /// A point held on the map (or a marker tapped): its address, «Маршрут сюда», and make it home, work or a favourite.
    private func pinCard(_ p: NavPlace) -> some View {
        card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(p.title).font(.system(size: 18, weight: .semibold, design: .rounded)).lineLimit(2)
                        if let a = p.subtitle { monoLine(a) }
                    }
                    Spacer(minLength: 0)
                    Button { nav.unpin() } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 24))
                            .foregroundStyle(Palette.ink.opacity(0.4))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Button("Маршрут сюда") { nav.route(to: p) }
                    .buttonStyle(NavButtonStyle(fill: Palette.vera))
                HStack(spacing: 8) {
                    mark("Дом", "house", nav.places.home?.id == p.id) { nav.places.setHome(p) }
                    mark("Работа", "briefcase", nav.places.work?.id == p.id) { nav.places.setWork(p) }
                    mark("Избранное", "star", nav.places.isFavorite(p)) {
                        if nav.places.isFavorite(p) { nav.places.removeFavorite(p) } else { name = p.title; naming = p }
                    }
                }
            }
        }
    }

    /// One of «Дом», «Работа», «Избранное» under the pin: filled when the point already is that.
    private func mark(_ title: String, _ icon: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: on ? icon + ".fill" : icon).font(.system(size: 18, weight: .semibold))
                Text(title).font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(on ? Palette.vera : Palette.ink.opacity(0.75))
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(RoundedRectangle(cornerRadius: 12).stroke(on ? Palette.vera.opacity(0.7) : Palette.ink.opacity(0.15)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Route is built: the destination, the big time, the arrival line and «Поехали» / «Сброс».
    private var readyCard: some View {
        card {
            VStack(alignment: .leading, spacing: 12) {
                Text(nav.destination ?? "")
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                timeView(size: 44)
                monoLine(arrivalLine)
                HStack(spacing: 10) {
                    option("без магистралей", $nav.avoidHighways)
                    // Toll roads: off by default on a motorbike, rarely changed — a small switch.
                    Button { nav.avoidTolls.toggle() } label: {
                        Label("без платных", systemImage: nav.avoidTolls ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(nav.avoidTolls ? Palette.vera.opacity(0.8) : Palette.ink.opacity(0.5))
                            .frame(minHeight: 40).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                monoLine("другие варианты — нажми на серую линию на карте")
                stopsBlock
                HStack(spacing: 10) {
                    Button("Поехали") { nav.go() }
                        .buttonStyle(NavButtonStyle(fill: Palette.vera))
                    Button("Сброс") { nav.stop() }
                        .buttonStyle(NavButtonStyle(fill: Palette.ink.opacity(0.1)))
                }
            }
        }
    }

    /// A route preference as a capsule toggle; changing it rebuilds the route (with its stops).
    private func option(_ title: String, _ on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle() } label: {
            Label(title, systemImage: on.wrappedValue ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(on.wrappedValue ? Palette.vera : Palette.ink.opacity(0.6))
                .padding(.horizontal, 12).frame(minHeight: 40)
                .background(Capsule().stroke(on.wrappedValue ? Palette.vera.opacity(0.7) : Palette.ink.opacity(0.2)))
        }
        .buttonStyle(.plain)
    }

    /// The stops on the way (each with ×) and «＋ Остановка»; while adding — what to do and «Отмена».
    @ViewBuilder private var stopsBlock: some View {
        ForEach(Array(nav.stops.enumerated()), id: \.element.id) { i, s in
            HStack(spacing: 8) {
                Text("\(i + 1)").font(.system(size: 12, weight: .bold, design: .monospaced))
                    .frame(width: 22, height: 22).background(Circle().fill(Palette.session.opacity(0.25)))
                Text(s.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 4)
                Button { nav.removeStop(s) } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 20)).foregroundStyle(Palette.ink.opacity(0.4))
                        .frame(width: 44, height: 36).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        if nav.addingStop {
            HStack(spacing: 8) {
                monoLine("остановка: найди в поиске, в «Моих местах» или удержи точку на карте")
                Button("Отмена") { nav.addingStop = false }.font(.system(size: 14, weight: .semibold))
            }
        } else {
            Button { nav.addingStop = true } label: {
                Label("Остановка по пути", systemImage: "plus.circle").font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.session).frame(minHeight: 40)
            }
            .buttonStyle(.plain)
        }
    }

    /// A point held on the map while adding a stop: its name and «Добавить остановку».
    private func stopPinCard(_ p: NavPlace) -> some View {
        card {
            VStack(alignment: .leading, spacing: 12) {
                Text(p.title).font(.system(size: 18, weight: .semibold, design: .rounded)).lineLimit(2)
                if let a = p.subtitle { monoLine(a) }
                HStack(spacing: 10) {
                    Button("Добавить остановку") { nav.route(to: p) }
                        .buttonStyle(NavButtonStyle(fill: Palette.session))
                    Button("Отмена") { nav.unpin() }
                        .buttonStyle(NavButtonStyle(fill: Palette.ink.opacity(0.1)))
                }
            }
        }
    }

    /// Guidance is on: the big remaining time, the arrival line, a small next-step line and «Стоп».
    private var guidingStrip: some View {
        card {
            VStack(alignment: .leading, spacing: 10) {
                if let step = nav.nextStep, !step.isEmpty {
                    // Google's own panel shows the manoeuvres; this is only a small hint.
                    Text(step)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Palette.ink.opacity(0.6))
                        .lineLimit(1)
                }
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        timeView(size: 34)
                        monoLine(arrivalLine)
                    }
                    Spacer(minLength: 8)
                    Button("Стоп") { nav.stop() }
                        .buttonStyle(NavButtonStyle(fill: Palette.ink.opacity(0.14)))
                        .frame(width: 120)
                }
            }
        }
    }

    /// Arrived: the same card, with the destination and «Сброс».
    private var arrivedCard: some View {
        card {
            VStack(alignment: .leading, spacing: 12) {
                Text("приехали")
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                monoLine(nav.destination ?? "")
                Button("Сброс") { nav.stop() }
                    .buttonStyle(NavButtonStyle(fill: Palette.ok, text: Palette.background))
            }
        }
    }

    /// Error: the same card, the message in orange and a button to dismiss it.
    private func failedCard(_ why: String) -> some View {
        card {
            VStack(alignment: .leading, spacing: 12) {
                Text(why)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Понятно") { nav.stop() }
                    .buttonStyle(NavButtonStyle(fill: Palette.ink.opacity(0.1)))
            }
        }
    }

    // MARK: Pieces


    /// The shared card: Palette.card, radius 13, full width.
    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 13).fill(Palette.card))
    }

    /// The remaining time in big monospaced digits, with its unit.
    private func timeView(size: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(eta.big)
                .font(.system(size: size, weight: .bold, design: .monospaced))
            if !eta.unit.isEmpty {
                Text(eta.unit)
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Palette.ink.opacity(0.6))
            }
        }
        .lineLimit(1)
    }

    private func monoLine(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(Palette.ink.opacity(0.6))
            .lineLimit(1)
    }

    private var eta: (big: String, unit: String) {
        guard let s = nav.remainingSeconds, s > 0 else { return ("—", "") }
        let m = Int(s / 60)
        return m >= 60 ? ("\(m / 60):" + String(format: "%02d", m % 60), "ч") : ("\(m)", "мин")
    }

    /// «приезд HH:MM · N км», in the monospaced line.
    private var arrivalLine: String {
        var parts: [String] = []
        if let s = nav.remainingSeconds, s > 0 {
            parts.append("приезд \(Date().addingTimeInterval(s).ruTime)")
        }
        if let d = nav.remainingMeters, d > 0 {
            parts.append(d >= 1000 ? String(format: "%.1f км", d / 1000) : "\(Int(d)) м")
        }
        return parts.joined(separator: " · ")
    }
}

/// Big capsule button for the navigator: 52 pt tall, full width in its card.
private struct NavButtonStyle: ButtonStyle {
    var fill: Color
    var text: Color = .white

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 18, weight: .semibold, design: .rounded))
            .foregroundStyle(text)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Capsule().fill(fill))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

private struct MapBox: UIViewRepresentable {
    let view: GMSMapView
    func makeUIView(context: Context) -> GMSMapView { view }
    func updateUIView(_ uiView: GMSMapView, context: Context) {}
}
