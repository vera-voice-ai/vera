import AppKit
import MapKit
import Observation
import SwiftUI

/// The map under the iPhone's «Путь»: a still picture around today's path, dark; the path and the visits are drawn
/// over it on the board (`PhoneTrack`), by the same projection (Web Mercator — MapKit's flat map and Google's tiles
/// share it). Google's map (Maps Static API) when the owner has put his key in (⚙ on the widget) — as on the phone;
/// else, or when Google refuses, Apple's (MapKit snapshot). Taken anew only when the path leaves the pictured area or
/// shrinks well inside it. Without network there is no picture — the board draws the path's shape alone.
@MainActor @Observable
final class TrackMap {
    struct Shot {
        let image: NSImage
        /// What the picture shows, in MapKit's flat projection.
        let rect: MKMapRect
        let source: String

        /// Where a coordinate lies in a picture drawn into `frame`.
        func point(_ lat: Double, _ lon: Double, in frame: CGRect) -> CGPoint {
            let m = MKMapPoint(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            return CGPoint(x: frame.minX + (m.x - rect.minX) / rect.width * frame.width,
                           y: frame.minY + (m.y - rect.minY) / rect.height * frame.height)
        }
    }

    private(set) var shot: Shot?
    /// Google's last refusal (a wrong key, the API not enabled), shown by ⚙.
    private(set) var googleProblem: String?
    /// When Google refused: after `retryAfter` it is asked again (an API switched on, a key's limits changed).
    @ObservationIgnored private var refusedAt: Date?
    static let retryAfter: TimeInterval = 300
    private(set) var hasKey = false
    /// «неделя» on the widget: the picture covers the last 7 days' paths instead of today's.
    var week = false { didSet { if week != oldValue { taking = nil; update(day: dayPoints, week: weekPoints) } } }
    @ObservationIgnored private var dayPoints: [(lat: Double, lon: Double)] = []
    @ObservationIgnored private var weekPoints: [(lat: Double, lon: Double)] = []
    @ObservationIgnored private var taking: MKMapRect?
    @ObservationIgnored private var points: [(lat: Double, lon: Double)] = []
    @ObservationIgnored private let keyFile: URL
    /// What the last picture was and Google's last refusal (without the key) — for whoever looks into it.
    @ObservationIgnored private let statusFile: URL

    /// The widget's shape (width / height) and the picture's size in points (pixels ×2).
    static let aspect = 1.25
    static let size = CGSize(width: 250, height: 200)

    init(dataRoot: URL) {
        keyFile = dataRoot.appending(path: "google-maps.json")
        statusFile = dataRoot.appending(path: "track-map.json")
        hasKey = key != nil
    }

    // MARK: The owner's key — a file in Vera's data (0600), as core-access.json; never shown or logged.

    private var key: String? {
        guard let d = try? Data(contentsOf: keyFile), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let k = o["key"] as? String, !k.isEmpty else { return nil }
        return k
    }

    func save(key: String) -> Bool {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.isEmpty { try? FileManager.default.removeItem(at: keyFile) }
        else {
            guard let data = try? JSONSerialization.data(withJSONObject: ["key": k]) else { return false }
            let tmp = keyFile.appendingPathExtension("tmp")
            guard FileManager.default.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]),
                  (try? FileManager.default.replaceItemAt(keyFile, withItemAt: tmp)) != nil else { return false }
        }
        hasKey = !k.isEmpty
        googleProblem = nil
        shot = nil; taking = nil
        update(points)
        return true
    }

    // MARK: The picture

    func update(day: [(lat: Double, lon: Double)], week: [(lat: Double, lon: Double)]) {
        dayPoints = day; weekPoints = week
        update(self.week ? week : day)
    }

    private func update(_ points: [(lat: Double, lon: Double)]) {
        self.points = points
        guard points.count > 1 else { return }
        let want = Self.area(points)
        if googleProblem != nil, let at = refusedAt, Date().timeIntervalSince(at) > Self.retryAfter { googleProblem = nil }
        let source = key != nil && googleProblem == nil ? "Google" : "Apple"
        if let have = taking ?? shot?.rect, shot == nil || shot?.source == source,
           have.contains(want.insetBy(dx: want.width * 0.12, dy: want.height * 0.12)), have.width < want.width * 2.2 { return }
        taking = want
        if source == "Google", let key { google(want, key: key) } else { apple(want) }
    }

    private func done(_ asked: MKMapRect, _ shot: Shot?) {
        guard let t = taking, MKMapRectEqualToRect(t, asked) else { return }
        taking = nil
        if let shot { self.shot = shot }
        writeStatus()
    }

    private func writeStatus() {
        let o: [String: Any] = ["source": shot?.source ?? "нет", "key": hasKey, "google_problem": googleProblem ?? NSNull(),
                                "at": Date().timeIntervalSince1970]
        if let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted]) { try? d.write(to: statusFile) }
    }

    private func apple(_ want: MKMapRect) {
        let o = MKMapSnapshotter.Options()
        o.mapRect = want
        o.size = Self.size
        o.appearance = NSAppearance(named: .darkAqua)
        let c = MKStandardMapConfiguration(emphasisStyle: .muted)
        c.pointOfInterestFilter = .excludingAll   // the configuration's own filter wins over the options'
        o.preferredConfiguration = c
        MKMapSnapshotter(options: o).start { [weak self] snap, _ in
            let image = snap?.image
            Task { @MainActor in self?.done(want, image.map { Shot(image: $0, rect: want, source: "Apple") }) }
        }
    }

    /// Google's tiles come at whole zoom levels: the deepest one whose picture still holds the wanted area; the shot's
    /// rect is what that picture really shows (at zoom z a point of the picture is 2^(20−z) of MapKit's map points).
    private func google(_ want: MKMapRect, key: String) {
        let z = max(0, min(20, Int(floor(min(log2(Self.size.width * 1_048_576 / want.width),
                                             log2(Self.size.height * 1_048_576 / want.height))))))
        let per = pow(2, Double(20 - z))
        let rect = MKMapRect(x: want.midX - Self.size.width * per / 2, y: want.midY - Self.size.height * per / 2,
                             width: Self.size.width * per, height: Self.size.height * per)
        let c = MKMapPoint(x: want.midX, y: want.midY).coordinate
        var u = URLComponents(string: "https://maps.googleapis.com/maps/api/staticmap")!
        u.queryItems = [
            URLQueryItem(name: "center", value: String(format: "%.6f,%.6f", c.latitude, c.longitude)),
            URLQueryItem(name: "zoom", value: String(z)),
            URLQueryItem(name: "size", value: "\(Int(Self.size.width))x\(Int(Self.size.height))"),
            URLQueryItem(name: "scale", value: "2"),
            URLQueryItem(name: "language", value: "ru"),
        ] + Self.darkStyle.map { URLQueryItem(name: "style", value: $0) } + [URLQueryItem(name: "key", value: key)]
        guard let url = u.url else { return }
        Task {
            var problem: String?
            var image: NSImage?
            do {
                let (data, resp) = try await URLSession.shared.data(from: url)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200, let i = NSImage(data: data) { image = i }
                else {
                    problem = "Google ответил \(code): \(String(decoding: data.prefix(300), as: UTF8.self))"
                        .replacingOccurrences(of: key, with: "<ключ>")
                }
            } catch { problem = nil }   // no network: neither map, the path's shape stays
            if let image { done(rect, Shot(image: image, rect: rect, source: "Google")) }
            else if let problem {
                googleProblem = problem
                refusedAt = Date()
                writeStatus()
                taking = nil
                update(points)   // Apple's map meanwhile
            } else { done(rect, nil) }
        }
        taking = rect
    }

    /// The board's night: dark land, dim roads, no business labels.
    static let darkStyle = [
        "element:geometry|color:0x16131c",
        "element:labels.text.fill|color:0x8a8494",
        "element:labels.text.stroke|color:0x16131c",
        "feature:poi|visibility:off",
        "feature:transit|visibility:off",
        "feature:road|element:geometry|color:0x2b2633",
        "feature:road.highway|element:geometry|color:0x3d3546",
        "feature:water|element:geometry|color:0x0b1622",
        "feature:landscape.natural|element:geometry|color:0x14201a",
    ]

    /// The path's bounds with a margin, widened to the widget's shape; at least ~400 m across.
    static func area(_ points: [(lat: Double, lon: Double)]) -> MKMapRect {
        let ms = points.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)) }
        var r = MKMapRect(x: ms.map(\.x).min()!, y: ms.map(\.y).min()!, width: 0, height: 0)
        r.size = MKMapSize(width: ms.map(\.x).max()! - r.minX, height: ms.map(\.y).max()! - r.minY)
        let minSide = 400 * MKMapPointsPerMeterAtLatitude(points[0].lat)
        var w = max(r.width * 1.3, minSide), h = max(r.height * 1.3, minSide / aspect)
        if w / h < aspect { w = h * aspect } else { h = w / aspect }
        return MKMapRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
    }
}

/// ⚙ on «Путь»: the owner's Google Maps Platform key for the Mac (Maps Static API). Typed by the owner only.
struct MapKeyButton: View {
    let map: TrackMap
    @State private var open = false
    @Environment(\.overlayLayer) private var layer

    var body: some View {
        // In the «Настройки» layer, from this button; a sheet where there is no layer.
        Button { if let layer { layer.toggle(.google) } else { open = true } } label: {
            Label(map.hasKey ? (map.googleProblem == nil ? "Google" : "Google ✕") : "Google", systemImage: "gearshape.fill")
                .font(.mono(6.5, .semibold)).foregroundStyle(map.googleProblem == nil ? Theme.config : Theme.warn)
                .padding(.horizontal, 4).padding(.vertical, 1.5)
                .background(.black.opacity(0.55), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Карта под путём: ключ Google Maps Platform")
        .overlaySource(.google)
        .sheet(isPresented: $open) { MapKeySetup(map: map, done: { open = false }) }
    }
}

struct MapKeySetup: View {
    let map: TrackMap
    var done: () -> Void
    @State private var key = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Карта Google под путём телефона").font(.system(size: 14, weight: .semibold))
            Text("Ключ Google Maps Platform с включённым Maps Static API (Google Cloud → APIs & Services → Credentials). Ключ телефона обычно ограничен iOS-приложением — для Мака нужен свой, с ограничением «Maps Static API».")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SecureField(map.hasKey ? "ключ задан — вставь новый, чтобы заменить" : "ключ API", text: $key)
                .textFieldStyle(.roundedBorder)
            if let p = map.googleProblem { Text(p).font(.system(size: 11)).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true) }
            if let error { Text(error).font(.system(size: 11)).foregroundStyle(Theme.warn) }
            Text("Хранится только в данных Веры на этом Маке (google-maps.json, только для тебя) и больше не показывается. Без ключа — карта Apple.")
                .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if map.hasKey { Button("Убрать ключ") { _ = map.save(key: ""); done() } }
                Spacer()
                Button("Отмена") { done() }.keyboardShortcut(.cancelAction)
                Button("Сохранить") {
                    if map.save(key: key) { key = ""; done() } else { error = "не удалось записать файл" }
                }
                .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(maxWidth: 520)
    }
}
