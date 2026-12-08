import Foundation
import HermesBridge
import Network

/// The Mac's end of the core's DevTools port (hermes-plugin/vera-mac/relay.py): every connection Hermes' browser
/// tools open on the server arrives as `open`, its bytes as `data`, its end as `close`; here each one becomes a TCP
/// connection to Vera's browser on 127.0.0.1:9333, and what the browser says goes back in the same items.
/// Bytes only — no CDP is read or kept here; of a connection's opening request only its path is noted (which page
/// Hermes works in: `/devtools/page/<target id>`), for the board.
final class CDPRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var connections: [Int: NWConnection] = [:]
    /// The page each connection is attached to (its target id), once its opening request was seen.
    private var pages: [Int: String] = [:]
    private var greeted: Set<Int> = []
    private var outbox: [JSONValue] = []
    private let queue = DispatchQueue(label: "space.vera.v03.cdp-relay")
    private let port: NWEndpoint.Port
    /// Something to send to the core (`push`).
    let ready: AsyncStream<Void>
    private let signal: AsyncStream<Void>.Continuation
    private(set) var opened = 0

    init(port: Int) {
        self.port = NWEndpoint.Port(rawValue: UInt16(port))!
        (ready, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    var active: Int { lock.withLock { connections.count } }
    /// The pages Hermes is attached to now (target ids, as in the browser's own tab list).
    var attachedPages: Set<String> { lock.withLock { Set(pages.values) } }

    /// Items from the core, in order.
    func apply(_ items: [JSONValue]) {
        for item in items {
            guard let s = item["s"]?.number.map(Int.init), let op = item["op"]?.string else { continue }
            switch op {
            case "open": open(s)
            case "data":
                guard let b64 = item["d"]?.string, let data = Data(base64Encoded: b64) else { continue }
                note(s, data)
                lock.withLock { connections[s] }?.send(content: data, completion: .contentProcessed { [weak self] e in
                    if e != nil { self?.end(s) }
                })
            case "close":
                lock.withLock { pages[s] = nil; greeted.remove(s); return connections.removeValue(forKey: s) }?.cancel()
            default: continue
            }
        }
    }

    /// Everything waiting for the core, taken.
    func take() -> [JSONValue] { lock.withLock { let o = outbox; outbox = []; return o } }

    func closeAll() {
        let all = lock.withLock { let c = connections; connections = [:]; outbox = []; pages = [:]; greeted = []; return c }
        all.values.forEach { $0.cancel() }
    }

    /// The first bytes of a connection: an HTTP request line (`GET /devtools/page/<id> HTTP/1.1`) — its page.
    private func note(_ s: Int, _ data: Data) {
        guard lock.withLock({ greeted.insert(s).inserted }) else { return }
        guard let line = String(decoding: data.prefix(200), as: UTF8.self).split(separator: "\r\n").first,
              line.hasPrefix("GET "), let range = line.range(of: "/devtools/page/") else { return }
        let id = line[range.upperBound...].prefix { $0 != " " && $0 != "?" && $0 != "/" }
        if !id.isEmpty { lock.withLock { pages[s] = String(id) } }
    }

    private func open(_ s: Int) {
        let c = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        lock.withLock { connections[s] = c; opened += 1 }
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .waiting: self?.end(s)       // the browser is closed: the tool sees the connection end
            default: break
            }
        }
        c.start(queue: queue)
        receive(s, c)
    }

    private func receive(_ s: Int, _ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.post(["s": .number(Double(s)), "op": .string("data"), "d": .string(data.base64EncodedString())])
            }
            if complete || error != nil { self.end(s); return }
            self.receive(s, c)
        }
    }

    /// The browser side ended (or failed): tell the core once.
    private func end(_ s: Int) {
        guard let c = lock.withLock({ pages[s] = nil; greeted.remove(s); return connections.removeValue(forKey: s) }) else { return }
        c.cancel()
        post(["s": .number(Double(s)), "op": .string("close")])
    }

    private func post(_ item: [String: JSONValue]) {
        lock.withLock { outbox.append(.object(item)) }
        signal.yield()
    }
}
