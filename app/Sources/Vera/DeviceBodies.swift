import SwiftUI

/// The board's machines in depth: the MacBook's keyboard coming toward the viewer under its screen, and the server's
/// case going away behind Vera-core (the tile is its front panel). Both are seen from above at one angle (`slant`), the
/// sides running to the same point over the middle. The parts themselves stay flat: they are read, not looked at.
enum DeviceDepth {
    /// How far a side edge moves toward the middle for a point of height.
    static let slant: CGFloat = 0.26
}

/// A surface lying flat: narrower at its far edge (top), straight edges, rows growing toward the viewer.
private struct Plane {
    let size: CGSize
    /// The far edge's width and the near edge's.
    var far: CGFloat { size.width - 2 * DeviceDepth.slant * size.height }

    /// A point of the surface: `u` across (0…1), `v` from the far edge (0) to the near one (1).
    func at(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
        let f = 0.8 * v + 0.2 * v * v
        let w = far + (size.width - far) * f
        return CGPoint(x: size.width / 2 + (u - 0.5) * w, y: size.height * f)
    }

    func quad(_ u0: CGFloat, _ u1: CGFloat, _ v0: CGFloat, _ v1: CGFloat, radius: CGFloat = 0) -> Path {
        let c = [at(u0, v0), at(u1, v0), at(u1, v1), at(u0, v1)]
        guard radius > 0 else { var p = Path(); p.addLines(c); p.closeSubpath(); return p }
        var p = Path()
        p.move(to: CGPoint(x: (c[0].x + c[1].x) / 2, y: c[0].y))
        for i in 1 ... 4 { p.addArc(tangent1End: c[i % 4], tangent2End: c[(i + 1) % 4], radius: radius) }
        p.closeSubpath()
        return p
    }
}

/// The MacBook's lower half: the keyboard, the trackpad, the front edge. The lit keys are the ones Vera answers to.
struct MacDeck: View {
    static let height: CGFloat = 200
    static let edge: CGFloat = 11
    /// Wider than the screen by what its sides spread on the way to the viewer.
    static func width(screen: CGFloat) -> CGFloat { screen + 2 * DeviceDepth.slant * (height - edge) }

    private static let rows: [[(String, CGFloat)]] = [
        [("esc", 1.5)] + (1 ... 12).map { ("F\($0)", 1) } + [("", 1)],
        [("`", 1)] + "1234567890-=".map { (String($0), 1) } + [("⌫", 1.5)],
        [("⇥", 1.5)] + "QWERTYUIOP[]\\".map { (String($0), 1) },
        [("⇪", 1.75)] + "ASDFGHJKL;'".map { (String($0), 1) } + [("↩", 1.75)],
        [("⇧", 2.25)] + "ZXCVBNM,./".map { (String($0), 1) } + [("⇧", 2.25)],
        [("fn", 1), ("⌃", 1), ("⌥", 1), ("⌘", 1.25), ("space", 5), ("⌘", 1.25), ("⌥", 1), ("←", 1), ("↑↓", 1), ("→", 1)],
    ]
    private static let live: Set<String> = ["esc", "L", "0", "↩", "⌘", "space"]

    var body: some View {
        Canvas { g, size in
            let plane = Plane(size: CGSize(width: size.width, height: size.height - Self.edge))
            let top = plane.quad(0, 1, 0, 1)
            g.fill(top, with: .linearGradient(Gradient(colors: [Color(red: 0.05, green: 0.036, blue: 0.062), Color(red: 0.105, green: 0.07, blue: 0.12)]),
                                              startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            g.stroke(top, with: .color(Theme.vera.opacity(0.7)), lineWidth: 1.4)
            // The hinge, right under the screen.
            g.fill(plane.quad(0.06, 0.94, 0, 0.03), with: .color(.black.opacity(0.7)))

            // The keyboard's well and the speakers beside it.
            let left: CGFloat = 0.13, right: CGFloat = 0.87, first: CGFloat = 0.07, last: CGFloat = 0.68
            g.fill(plane.quad(left - 0.005, right + 0.005, first - 0.015, last + 0.012, radius: 5), with: .color(.black.opacity(0.55)))
            for side in [CGFloat(0.035), 0.89] {
                for i in 0 ..< 15 {
                    for j in 0 ..< 12 {
                        let p = plane.at(side + CGFloat(i) * 0.0054, first + 0.02 + CGFloat(j) * 0.052)
                        g.fill(Path(ellipseIn: CGRect(x: p.x - 1, y: p.y - 0.7, width: 2, height: 1.4)), with: .color(.white.opacity(0.13)))
                    }
                }
            }
            let step = (last - first) / CGFloat(Self.rows.count)
            for (r, row) in Self.rows.enumerated() {
                let unit = (right - left) / row.reduce(0) { $0 + $1.1 }
                var u = left
                let v = first + CGFloat(r) * step
                for (name, width) in row {
                    let on = Self.live.contains(name)
                    let key = plane.quad(u + 0.0016, u + width * unit - 0.0016, v + 0.009, v + step - 0.009, radius: 3)
                    g.fill(key, with: .color(on ? Theme.vera.opacity(0.26) : Color(red: 0.1, green: 0.08, blue: 0.12)))
                    g.stroke(key, with: .color(on ? Theme.vera.opacity(0.9) : .white.opacity(0.13)), lineWidth: 0.8)
                    let c = plane.at(u + width * unit / 2, v + step / 2)
                    g.draw(Text(name == "space" ? "" : name).font(.mono(8, on ? .bold : .regular))
                        .foregroundStyle(.white.opacity(on ? 0.95 : 0.4)), at: c)
                    u += width * unit
                }
            }
            let pad = plane.quad(0.36, 0.64, 0.73, 0.97, radius: 7)
            g.fill(pad, with: .color(.white.opacity(0.035)))
            g.stroke(pad, with: .color(.white.opacity(0.2)), lineWidth: 0.9)

            // The front edge, with the notch the lid is opened by.
            let y = size.height - Self.edge
            let front = UnevenRoundedRectangle(bottomLeadingRadius: 9, bottomTrailingRadius: 9)
                .path(in: CGRect(x: 0, y: y, width: size.width, height: Self.edge).insetBy(dx: 0.7, dy: 0.7))
            g.fill(front, with: .color(Color(red: 0.15, green: 0.09, blue: 0.16)))
            g.stroke(front, with: .color(Theme.vera.opacity(0.8)), lineWidth: 1.4)
            g.fill(UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4)
                .path(in: CGRect(x: size.width / 2 - 75, y: y, width: 150, height: 4)), with: .color(Theme.vera.opacity(0.4)))
        }
        .help("⌘L — говорить · Esc — к доске · ⌘0 — масштаб 100 % · пробел — двигать доску · ⌘↩ — отправить")
    }
}

/// The server's case behind Vera-core: its lid going away from the panel, with the server's name on it.
struct ServerLid: View {
    static let height: CGFloat = 112
    /// The case goes on down behind the panel's rounded corners.
    static let behind: CGFloat = 18
    let title: String
    let note: String

    var body: some View {
        Canvas { g, size in
            let plane = Plane(size: CGSize(width: size.width, height: size.height - Self.behind))
            let face = CGRect(x: 0.8, y: plane.size.height, width: size.width - 1.6, height: Self.behind)
            g.fill(Path(face), with: .color(Color(red: 0.2, green: 0.135, blue: 0.06)))
            let lid = plane.quad(0, 1, 0, 1)
            g.fill(lid, with: .linearGradient(Gradient(colors: [Color(red: 0.045, green: 0.034, blue: 0.03), Color(red: 0.13, green: 0.092, blue: 0.05)]),
                                              startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            // The vents at the back and the seam of the cover.
            for i in 0 ..< 44 {
                let u = 0.05 + CGFloat(i) * 0.0207
                g.fill(plane.quad(u, u + 0.011, 0.12, 0.4), with: .color(.black.opacity(0.6)))
            }
            var seam = Path()
            seam.move(to: plane.at(0.015, 0.52)); seam.addLine(to: plane.at(0.985, 0.52))
            g.stroke(seam, with: .color(Theme.hermes.opacity(0.3)), lineWidth: 1)
            for u in [CGFloat(0.025), 0.975] {
                for v in [CGFloat(0.1), 0.62, 0.9] {
                    let p = plane.at(u, v)
                    g.stroke(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 2, width: 6, height: 4)), with: .color(.white.opacity(0.28)), lineWidth: 0.8)
                }
            }
            g.stroke(lid, with: .color(Theme.hermes.opacity(0.75)), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
        }
        .overlay(alignment: .bottom) {
            HStack(spacing: 10) {
                Text(title).font(.mono(11, .bold)).tracking(1.6).foregroundStyle(.white.opacity(0.85))
                Text(note).font(.mono(8.5)).foregroundStyle(.white.opacity(0.5))
            }
            .fixedSize().padding(.bottom, 17 + Self.behind)
        }
        .allowsHitTesting(false)
    }
}
