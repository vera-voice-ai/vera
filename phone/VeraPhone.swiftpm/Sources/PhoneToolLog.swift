import Foundation
import Observation
import PhoneWire

/// What Hermes asked of this phone through its tools (plugin vera-phone, via Vera) and what the phone answered — for the
/// scheme's registry. Today's calls also go to `Documents/Sensors/<day>/hermes.jsonl` (the Mac copies it home) and come
/// back from there after a relaunch.
@MainActor @Observable
final class PhoneToolLog {
    struct Call: Identifiable, Sendable {
        let id = UUID()
        let at: Date
        let tool: PhoneTool
        let what: String
        let ok: Bool
        let reply: String
    }

    private(set) var calls: [Call] = []
    @ObservationIgnored private let log = DayLog(name: "hermes.jsonl")

    init() { load() }

    func record(_ tool: PhoneTool, what: String, ok: Bool, reply: String) {
        calls.insert(Call(at: Date(), tool: tool, what: what, ok: ok, reply: reply), at: 0)
        if calls.count > 50 { calls.removeLast(calls.count - 50) }
        log.write(["tool": tool.rawValue, "what": what, "ok": ok, "reply": reply])
    }

    func count(_ tool: PhoneTool) -> Int { calls.filter { $0.tool == tool }.count }
    func last(_ tool: PhoneTool) -> Call? { calls.first { $0.tool == tool } }

    private func load() {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appending(path: "Sensors").appending(path: f.string(from: Date())).appending(path: "hermes.jsonl")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        for line in text.split(separator: "\n") {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let tool = (o["tool"] as? String).flatMap(PhoneTool.init(rawValue:)) else { continue }
            calls.insert(Call(at: Date(timeIntervalSince1970: o["ts"] as? Double ?? 0), tool: tool, what: o["what"] as? String ?? "",
                              ok: o["ok"] as? Bool ?? false, reply: o["reply"] as? String ?? ""), at: 0)
        }
    }
}
