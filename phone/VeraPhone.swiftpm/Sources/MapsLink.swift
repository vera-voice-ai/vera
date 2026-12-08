import CoreLocation
import Foundation

/// A link copied from Google Maps, read into places: a point, a route (with its stops), or a search. Short shared
/// links (`maps.app.goo.gl`, `goo.gl/maps`) are first followed to the full address (one request to Google; nothing of
/// ours is sent). The route starts where the owner is: a link's own starting point is dropped.
enum MapsLink {
    struct Point: Equatable, Sendable { var title: String; var lat: Double?; var lon: Double? }

    enum Parsed: Equatable, Sendable {
        /// One place.
        case point(Point)
        /// Through the stops to the last point (in order).
        case route([Point])
        /// Only words (a search the link carried): goes into «Куда едем?».
        case search(String)
        case none
    }

    static func isShort(_ url: URL) -> Bool {
        let h = url.host()?.lowercased() ?? ""
        return h == "maps.app.goo.gl" || (h == "goo.gl" && url.path().hasPrefix("/maps"))
    }

    static func isGoogleMaps(_ url: URL) -> Bool {
        let h = url.host()?.lowercased() ?? ""
        return isShort(url) || ((h.hasSuffix("google.com") || h.hasPrefix("google.") || h.contains(".google.")) && url.path().hasPrefix("/maps"))
            || h == "maps.google.com"
    }

    /// Follows a short link to the full one (the redirects); a full link comes back as it is.
    static func resolve(_ url: URL) async -> URL {
        guard isShort(url) else { return url }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        guard let (_, response) = try? await URLSession.shared.data(for: req), let final = response.url else { return url }
        return final
    }

    static func parse(_ url: URL) -> Parsed {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return .none }
        let q = Dictionary((c.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        // The official form: ?api=1&destination=…&waypoints=a|b
        if let d = q["destination"], !d.isEmpty {
            let stops = (q["waypoints"] ?? "").split(separator: "|").map { point(String($0)) }
            return stops.isEmpty ? .point(point(d)) : .route(stops + [point(d)])
        }
        let path = c.percentEncodedPath
        let parts = path.split(separator: "/").map { String($0).removingPercentEncoding?.replacingOccurrences(of: "+", with: " ") ?? String($0) }
        let data = parts.first { $0.hasPrefix("data=") } ?? ""
        if let i = parts.firstIndex(of: "dir") {
            // /maps/dir/<from>/<stop>…/<to>/@…/data=…: the named points' coordinates are in data, in order.
            var names = Array(parts[(i + 1)...].prefix { !$0.hasPrefix("@") && !$0.hasPrefix("data=") })
            var coords = pairs(data, lonKey: "1d", latKey: "2d")
            var points: [Point] = []
            for n in names {
                if let p = coordinate(n) { points.append(p); continue }
                if n.isEmpty || isHere(n) { points.append(Point(title: "", lat: nil, lon: nil)); continue }
                let xy = coords.isEmpty ? nil : coords.removeFirst()
                points.append(Point(title: n, lat: xy?.lat, lon: xy?.lon))
            }
            names.removeAll()
            // The start is where the owner is now.
            if points.count > 1 { points.removeFirst() }
            points.removeAll { $0.title.isEmpty && $0.lat == nil }
            if points.count == 1 { return .point(points[0]) }
            return points.isEmpty ? .none : .route(points)
        }
        if let i = parts.firstIndex(of: "place"), i + 1 < parts.count {
            // /maps/place/<name>/@lat,lng,z/data=…!3d<lat>!4d<lng>: the place's own coordinates over the camera's.
            let name = parts[i + 1]
            if let p = coordinate(name) { return .point(p) }
            let own = pairs(data, lonKey: "4d", latKey: "3d", latFirst: true).last
            let cam = parts.first { $0.hasPrefix("@") }.flatMap { coordinate(String($0.dropFirst())) }
            return .point(Point(title: name, lat: own?.lat ?? cam?.lat, lon: own?.lon ?? cam?.lon))
        }
        if let i = parts.firstIndex(of: "search"), i + 1 < parts.count {
            let s = parts[i + 1]
            if let p = coordinate(s) { return .point(p) }
            return .search(s)
        }
        for key in ["q", "query", "daddr", "ll"] {
            if let v = q[key], !v.isEmpty {
                if let p = coordinate(v) { return .point(p) }
                if key != "ll" { return .search(v.replacingOccurrences(of: "+", with: " ")) }
            }
        }
        if let at = parts.first(where: { $0.hasPrefix("@") }), let p = coordinate(String(at.dropFirst())) { return .point(p) }
        return .none
    }

    /// «12.91,100.86» (optionally with a zoom after) → a point named by its coordinates.
    static func coordinate(_ s: String) -> Point? {
        let f = s.split(separator: ",").prefix(2).map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard f.count == 2, let lat = f[0], let lon = f[1], abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        return Point(title: String(format: "%.5f, %.5f", lat, lon), lat: lat, lon: lon)
    }

    private static func isHere(_ s: String) -> Bool {
        let l = s.lowercased()
        return l.contains("my location") || l.contains("моё местоположение") || l.contains("мое местоположение")
            || l.contains("current location")
    }

    private static func point(_ s: String) -> Point {
        let s = s.replacingOccurrences(of: "+", with: " ").trimmingCharacters(in: .whitespaces)
        return coordinate(s) ?? Point(title: s, lat: nil, lon: nil)
    }

    /// The coordinate pairs in a `data=` blob: `!1d<lng>!2d<lat>` (route points) or `!3d<lat>!4d<lng>` (a place).
    private static func pairs(_ data: String, lonKey: String, latKey: String, latFirst: Bool = false) -> [(lat: Double, lon: Double)] {
        let tokens = data.split(separator: "!").map(String.init)
        var out: [(lat: Double, lon: Double)] = []
        var i = 0
        while i + 1 < tokens.count {
            let a = tokens[i], b = tokens[i + 1]
            if latFirst, a.hasPrefix(latKey), b.hasPrefix(lonKey), let la = Double(a.dropFirst(2)), let lo = Double(b.dropFirst(2)) {
                out.append((la, lo)); i += 2; continue
            }
            if !latFirst, a.hasPrefix(lonKey), b.hasPrefix(latKey), let lo = Double(a.dropFirst(2)), let la = Double(b.dropFirst(2)) {
                out.append((la, lo)); i += 2; continue
            }
            i += 1
        }
        return out
    }
}
