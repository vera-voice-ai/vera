import AppKit
import Foundation
import HermesBridge

/// The owner's shorts for the core (plugin vera-mac): `mac_video` is a request file in the core's data, the Mac picks
/// it up with `plugin.vera-mac.video_take` every 2 s (that call is also its heartbeat — silent Mac, the tool says so at
/// once), does it with `VideoHands` off the main thread and answers with `…video_done`. `send` carries a finished short to the
/// core in chunks (`…video_put`, on a side connection so the conversation is not held up), for Hermes to send to the owner.
/// Works the same with the core on the server or on this Mac.
@MainActor @Observable
final class VideoBridge {
    let board: BoardModel
    /// What the hands do now, for a glance; nil when idle.
    private(set) var busy: String?
    /// The studio's short in progress (`mac_studio render` runs in the background): «name · step (done/total)».
    private(set) var studio: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var delivering: Task<Void, Never>?
    static let chunk = 256 * 1024

    init(board: BoardModel) { self.board = board; studio = StudioHands.now() }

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
        studio = StudioHands.now()
        if board.gatewayState == .connected, delivering == nil, !StudioHands.deliveries().isEmpty {
            delivering = Task { [weak self] in
                await self?.deliver()
                self?.delivering = nil
            }
        }
        guard board.gatewayState == .connected,
              let reply = try? await board.quietCall("plugin.vera-mac.video_take", [:], timeout: .seconds(10)) else { return }
        for request in reply["requests"]?.array ?? [] {
            guard let id = request["id"]?.string, let action = request["action"]?.string else { continue }
            let name = request["name"]?.string ?? ""
            busy = "\(action) \(name)"
            // The work may take minutes (a transcription): meanwhile the heartbeat goes on, or the core thinks the
            // Mac is gone and gives up on the request.
            let beat = Task { [board] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3))
                    _ = try? await board.quietCall("plugin.vera-mac.video_take", ["busy": .bool(true)], timeout: .seconds(10))
                }
            }
            defer { beat.cancel() }
            let (ok, text): (Bool, String)
            if action == "send" {
                (ok, text) = await send(id: id, name: name)
            } else {
                let keep = request["keep"]?.string ?? "", frame = request["frame"]?.string ?? "auto"
                let captions = request["captions"]?.bool ?? true
                let payload = request["payload"] ?? .null
                (ok, text) = await Task.detached(priority: .userInitiated) { () -> (Bool, String) in
                    do {
                        switch action {
                        case "inbox": return (true, VideoHands.inbox())
                        case "transcribe": return (true, try VideoHands.transcribe(name))
                        case "render": return (true, try VideoHands.render(name, keep: keep, frame: frame, captions: captions))
                        // The studio (tool mac_studio) shares this queue: the same Mac, the same folder.
                        case "studio_heroes": return (true, StudioHands.heroList())
                        case "studio_hero": return (true, try StudioHands.hero(payload.object ?? [:]))
                        case "studio_render": return (true, try StudioHands.render(name, project: payload))
                        case "studio_anim": return (true, try StudioHands.anim(name, project: payload))
                        case "studio_status": return (true, try StudioHands.status(name))
                        case "studio_pictures": return (true, try StudioHands.pictures(name, job: payload))
                        case "studio_probes": return (true, try StudioHands.probes(name, job: payload))
                        default: return (false, "неизвестное действие \(action)")
                        }
                    } catch { return (false, error.localizedDescription) }
                }.value
            }
            busy = nil
            _ = try? await board.quietCall("plugin.vera-mac.video_done", ["id": .string(id), "ok": .bool(ok), "text": .string(text)])
        }
    }

    /// The studio's series (`mac_studio pictures`): each picture, as soon as it is drawn, to the core — the plugin posts
    /// it to the owner's Telegram (no model in between). In order; a picture the core did not take is tried next tick.
    private func deliver() async {
        for name in StudioHands.deliveries() {
            let (pictures, over, failure) = StudioHands.pending(name)
            for pic in pictures.sorted(by: { $0.n < $1.n }) {
                if pic.url.pathExtension == "mp4" {
                    // A probe for the owner's feed: the clip as it is, with what it tests; the phone takes it from the core.
                    guard let clip = try? Data(contentsOf: pic.url) else { continue }
                    var meta = pic.meta
                    // The probes in the batch (the status' own total counts its steps: voices and frames).
                    meta["batch"] = .string(name); meta["total"] = pic.meta["of"] ?? .number(Double(pic.total))
                    guard await upload(clip, method: "plugin.vera-mac.feed_put", extra: meta) else { return }
                    StudioHands.markSent(name, pic.url.lastPathComponent)
                    continue
                }
                guard let png = try? Data(contentsOf: pic.url) else { continue }
                // JPEG for the road: a 1.5 MB PNG took ~13 s to reach the core; Telegram recompresses photos anyway.
                let jpeg = NSBitmapImageRep(data: png)?.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
                let data = jpeg ?? png
                let file = jpeg == nil ? pic.url.lastPathComponent : pic.url.deletingPathExtension().lastPathComponent + ".jpg"
                guard await upload(data, method: "plugin.vera-mac.studio_pic", extra: [
                    "name": .string(name), "file": .string(file), "n": .number(Double(pic.n)),
                    "total": .number(Double(pic.total)), "caption": .string(pic.caption)]) else { return }
                StudioHands.markSent(name, pic.url.lastPathComponent)
            }
            if over && StudioHands.pending(name).pictures.isEmpty {
                if !failure.isEmpty {
                    _ = try? await board.quietCall("plugin.vera-mac.studio_note", ["text": .string(failure)], timeout: .seconds(30))
                }
                StudioHands.setDeliveries(StudioHands.deliveries().filter { $0 != name })
            }
        }
    }

    /// A file to the core in chunks over a side connection (the conversation is not held up); true — taken whole.
    private func upload(_ data: Data, method: String, extra: [String: JSONValue]) async -> Bool {
        guard let side = try? await board.sideConnection() else { return false }
        defer { Task { await side.disconnect() } }
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)
        var offset = 0
        repeat {
            let end = min(data.count, offset + Self.chunk)
            var p = extra
            p["id"] = .string(String(id)); p["offset"] = .number(Double(offset))
            p["data"] = .string(data[offset..<end].base64EncodedString()); p["last"] = .bool(end == data.count)
            let r = try? await side.call(method, params: .object(p), timeout: .seconds(60))
            guard r?["ok"]?.bool == true else { return false }
            offset = end
        } while offset < data.count
        return true
    }

    /// A finished short, chunk by chunk, to the core.
    private func send(id: String, name: String) async -> (Bool, String) {
        guard let url = try? VideoHands.file(name, in: VideoHands.ready), let data = try? Data(contentsOf: url) else {
            return (false, "в «готовые» нет «\(name)»")
        }
        guard data.count <= VideoHands.maxSend else { return (false, "файл больше 50 МБ — Telegram такой не примет") }
        guard let side = try? await board.sideConnection() else { return (false, "нет второго соединения с ядром") }
        defer { Task { await side.disconnect() } }
        var offset = 0
        repeat {
            let end = min(data.count, offset + Self.chunk)
            let r = try? await side.call("plugin.vera-mac.video_put", params: .object([
                "id": .string(id), "offset": .number(Double(offset)),
                "data": .string(data[offset..<end].base64EncodedString()), "last": .bool(end == data.count)]), timeout: .seconds(30))
            guard r?["ok"]?.bool == true else { return (false, "ядро не приняло файл: \(r?["error"]?.string ?? "нет ответа")") }
            offset = end
        } while offset < data.count
        return (true, "передано")
    }
}
