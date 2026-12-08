import Foundation
import HermesBridge

/// The Mac's own settings for the core (plugin vera-mac, `mac_control`): the tool writes a request, the Mac picks it up
/// with `plugin.vera-mac.control_take` every 2 s (its heartbeat for these hands), does it with `MacControl` — the same
/// hands as the owner's voice commands — and answers with `…control_done`.
@MainActor
final class ControlBridge {
    let board: BoardModel
    private var task: Task<Void, Never>?

    init(board: BoardModel) { self.board = board }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func tick() async {
        guard board.gatewayState == .connected,
              let reply = try? await board.quietCall("plugin.vera-mac.control_take", [:], timeout: .seconds(10)) else { return }
        for request in reply["requests"]?.array ?? [] {
            guard let id = request["id"]?.string, let name = request["action"]?.string else { continue }
            let app = request["app"]?.string, value = request["value"]?.number
            let out: MacControl.Outcome
            if let action = MacAction(rawValue: name) {
                out = await Task.detached(priority: .userInitiated) { MacControl.run(action, app: app, value: value) }.value
            } else {
                out = .init(ok: false, text: "неизвестное действие \(name)", spoken: false)
            }
            _ = try? await board.quietCall("plugin.vera-mac.control_done", ["id": .string(id), "ok": .bool(out.ok), "text": .string(out.text)])
        }
    }
}
