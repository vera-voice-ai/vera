import SwiftUI

/// The board is laid out in fixed places (`OrganismBoard`, the MacBook's band, «Разговоры»): a card whose content grows
/// taller than its place spills over its neighbours or is cut, and nothing says so. `--snapshot-fit` measures every
/// placed card at its width and prints those that do not fit (snapshot only, never in a run).
@MainActor
enum FitCheck {
    static var on = false
    /// Card name → (the height its content needs, the height its place gives).
    private(set) static var misfits: [String: (need: CGFloat, have: CGFloat)] = [:]

    static func note(_ name: String, need: CGFloat, have: CGFloat) {
        if need > have + 1 { misfits[name] = (need, have) } else { misfits[name] = nil }
    }

    /// One line per card that does not fit; empty when all do.
    static var report: String {
        misfits.sorted { $0.key < $1.key }
            .map { "не влезает: \($0.key) — нужно \(Int($0.value.need.rounded())), места \(Int($0.value.have.rounded()))" }
            .joined(separator: "\n")
    }
}

extension View {
    /// A card in a fixed place of `size`, top-left; with `--snapshot-fit` the least height its content can take at that
    /// width (asked for zero: text that cannot wrap, fixed rows; a list that clips its oldest lines gives them up) is
    /// checked against it.
    @ViewBuilder func slot(_ name: String, _ size: CGSize) -> some View {
        if FitCheck.on {
            FitProbe(name: name, have: size.height) { self }.frame(width: size.width, height: size.height, alignment: .topLeading)
        } else {
            frame(width: size.width, height: size.height, alignment: .topLeading)
        }
    }
}

/// Lays its one child out as given and notes the child's answer to a proposal of no height.
private struct FitProbe: Layout {
    let name: String
    let have: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        if let child = subviews.first {
            let need = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: 0)).height
            MainActor.assumeIsolated { FitCheck.note(name, need: need, have: have) }
        }
        return proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
