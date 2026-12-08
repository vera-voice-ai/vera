import Foundation

#if os(macOS)
/// Vera's core on the owner's server (docs/core-on-server.md): Hermes' gateway there, reached through one SSH link
/// the Mac keeps open — Hermes' own way for a client that forwards the gateway's loopback port
/// (`hermes gateway tickets --serve`). On the server Vera's key may do nothing else: its `authorized_keys` line forces
/// that command and allows only port forwarding (no shell).
///
///   ssh -M (master, kept open)  ──  ssh (tickets: hello with the gateway's endpoint, then a ticket per line)
///   ssh -O forward -L 127.0.0.1:<local>:127.0.0.1:<gateway port on the server>
///
/// The ticket is a credential: it goes into the WebSocket subprotocol and nowhere else (never logged or described).
public actor RemoteGateway {
    public struct Config: Sendable, Equatable {
        /// `user@host` of the core (`core_server` in local.json names root for maintenance; the board goes as `vera`).
        public let target: String
        public let key: URL
        public let knownHosts: URL
        public let control: URL
        public init(target: String, key: URL, knownHosts: URL, control: URL) {
            self.target = target; self.key = key; self.knownHosts = knownHosts; self.control = control
        }

        /// From Vera's data: the server's host from `core_server` (the board's user is always `vera`), the key in
        /// `core-ssh/`. Nil when either is missing.
        public static func load(dataRoot: URL) -> Config? {
            guard let server = LocalSettings.load(dataRoot: dataRoot).coreServer else { return nil }
            let host = server.split(separator: "@").last.map(String.init) ?? server
            let dir = dataRoot.appending(path: "core-ssh")
            let key = dir.appending(path: "id_ed25519")
            guard FileManager.default.fileExists(atPath: key.path) else { return nil }
            // A short path: a unix socket's path must fit 104 bytes (the data folder's own path is too long).
            let control = URL(filePath: NSTemporaryDirectory()).appending(path: "vera-core-\(getuid()).sock")
            return Config(target: "vera@\(host)", key: key, knownHosts: dir.appending(path: "known_hosts"), control: control)
        }
    }

    public enum Failure: Error, CustomStringConvertible {
        case link(String)
        case gateway(String)
        public var description: String {
            switch self {
            case .link(let m): "SSH до ядра: \(m)"
            case .gateway(let m): "шлюз на сервере: \(m)"
            }
        }
    }

    public let config: Config
    static let ssh = URL(filePath: "/usr/bin/ssh")
    private var master: Process?
    private var tickets: Process?
    private var ticketsIn: FileHandle?
    private var lines: LineReader?
    private var endpointJSON: [String: Any]?
    private var forwarded: (local: Int, remote: Int)?
    private var nextId = 1

    public init(config: Config) { self.config = config }

    private var common: [String] {
        ["-i", config.key.path, "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes", "-o", "StrictHostKeyChecking=accept-new",
         "-o", "UserKnownHostsFile=\(config.knownHosts.path)", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
         "-o", "ConnectTimeout=15"]
    }

    /// A ready attach result for a fresh dial: the forwarded URL and a single-use ticket.
    public func attach() async throws -> GatewayAttachResult {
        do { return try await attachOnce() } catch {
            // A gateway restarted on the server (new port, stale ticket server) or a dropped link: once more, fresh.
            closeTickets()
            return try await attachOnce()
        }
    }

    public func close() {
        closeTickets()
        master?.terminate(); master = nil
        forwarded = nil
        try? FileManager.default.removeItem(at: config.control)
    }

    private func attachOnce() async throws -> GatewayAttachResult {
        try await ensureMaster()
        try await ensureTickets()
        guard let endpoint = endpointJSON, let origin = endpoint["api_origin"] as? String,
              let remotePort = URLComponents(string: origin)?.port else { throw Failure.gateway("нет адреса шлюза") }
        let local = try await ensureForward(remote: remotePort)
        let ticket = try await mint()
        let attach: [String: Any] = [
            "state": "ready", "url": "ws://127.0.0.1:\(local)/api/ws", "protocol": Self.wire,
            "protocols": [Self.wire, Self.ticketPrefix + ticket], "endpoint": endpoint,
        ]
        let data = try JSONSerialization.data(withJSONObject: attach)
        return try JSONDecoder().decode(GatewayAttachResult.self, from: data)
    }

    /// The WebSocket wire and the ticket subprotocol (Hermes' `gateway_ws_target`; contract in hermes.lock.json).
    static let wire = "hermes-gateway-v1"
    static let ticketPrefix = "hermes-gateway-ticket."

    private func control(_ args: [String]) async -> Int32 {
        let p = Process()
        p.executableURL = Self.ssh
        p.arguments = ["-S", config.control.path] + args + [config.target]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return -1 }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async { p.waitUntilExit(); c.resume() }
        }
        return p.terminationStatus
    }

    private func ensureMaster() async throws {
        // A live master on the socket is reused, ours or not: an earlier Vera (a snapshot, a crash) may have left one,
        // and a second master would only take the socket from it.
        if await control(["-O", "check"]) == 0 { return }
        master?.terminate(); master = nil; forwarded = nil
        try? FileManager.default.removeItem(at: config.control)
        let p = Process()
        p.executableURL = Self.ssh
        p.arguments = common + ["-M", "-S", config.control.path, "-N", config.target]
        let err = Pipe()
        p.standardError = err; p.standardOutput = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { throw Failure.link("ssh не запустился") }
        master = p
        for _ in 0..<60 {
            if !p.isRunning {
                let text = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                throw Failure.link(text.split(separator: "\n").last.map(String.init) ?? "соединение закрыто")
            }
            if await control(["-O", "check"]) == 0 { return }
            try? await Task.sleep(for: .milliseconds(250))
        }
        throw Failure.link("сервер не ответил за 15 с")
    }

    private func ensureTickets() async throws {
        if tickets?.isRunning == true, endpointJSON != nil { return }
        closeTickets()
        let p = Process()
        p.executableURL = Self.ssh
        // Through the master: no new handshake. The server runs its forced command (the ticket service) whatever is asked.
        p.arguments = ["-S", config.control.path, "-T", config.target]
        let input = Pipe(), output = Pipe()
        p.standardInput = input; p.standardOutput = output; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { throw Failure.link("ssh не запустился") }
        tickets = p
        ticketsIn = input.fileHandleForWriting
        lines = LineReader(output.fileHandleForReading)
        guard let hello = try await nextLine(timeout: .seconds(20)),
              let obj = try? JSONSerialization.jsonObject(with: Data(hello.utf8)) as? [String: Any] else {
            closeTickets(); throw Failure.gateway("служба тикетов не ответила")
        }
        if obj["type"] as? String == "error" {
            let e = obj["error"] as? [String: Any]
            closeTickets(); throw Failure.gateway((e?["message"] as? String) ?? (e?["code"] as? String) ?? "не готов")
        }
        guard obj["type"] as? String == "hello", let endpoint = obj["endpoint"] as? [String: Any] else {
            closeTickets(); throw Failure.gateway("непонятный ответ службы тикетов")
        }
        endpointJSON = endpoint
    }

    private func nextLine(timeout: Duration) async throws -> String? {
        guard let lines else { return nil }
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let line = lines.take() { return line }
            if lines.ended { return nil }
            try await Task.sleep(for: .milliseconds(30))
        }
        return nil
    }

    private func ensureForward(remote: Int) async throws -> Int {
        if let f = forwarded, f.remote == remote { return f.local }
        if let f = forwarded { _ = await control(["-O", "cancel", "-L", "127.0.0.1:\(f.local):127.0.0.1:\(f.remote)"]) }
        forwarded = nil
        let local = Self.freePort()
        guard await control(["-O", "forward", "-L", "127.0.0.1:\(local):127.0.0.1:\(remote)"]) == 0 else {
            throw Failure.link("порт шлюза не пробросился")
        }
        forwarded = (local, remote)
        return local
    }

    private func mint() async throws -> String {
        guard let input = ticketsIn else { throw Failure.gateway("нет службы тикетов") }
        let id = nextId; nextId += 1
        input.write(Data("{\"id\":\(id),\"purpose\":\"interactive\"}\n".utf8))
        guard let line = try await nextLine(timeout: .seconds(15)),
              let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
            throw Failure.gateway("тикет не пришёл")
        }
        guard obj["ok"] as? Bool == true, let ticket = obj["ticket"] as? String, !ticket.isEmpty else {
            let e = obj["error"] as? [String: Any]
            throw Failure.gateway((e?["code"] as? String) ?? "тикет не выдан")
        }
        return ticket
    }

    private func closeTickets() {
        lines?.stop()
        try? ticketsIn?.close()
        tickets?.terminate()
        tickets = nil; ticketsIn = nil; lines = nil; endpointJSON = nil
    }

    /// A free loopback port, chosen by the OS.
    static func freePort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { Darwin.close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        return Int(UInt16(bigEndian: addr.sin_port))
    }
}

/// Lines from a pipe, read in the background; taken one by one.
final class LineReader: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var queue: [String] = []
    private var done = false
    private let handle: FileHandle

    init(_ handle: FileHandle) {
        self.handle = handle
        handle.readabilityHandler = { [weak self] h in
            let data = h.availableData
            self?.feed(data)
        }
    }

    private func feed(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        if data.isEmpty { done = true; handle.readabilityHandler = nil; return }
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            queue.append(String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self))
            buffer.removeSubrange(buffer.startIndex...nl)
        }
    }

    func take() -> String? { lock.lock(); defer { lock.unlock() }; return queue.isEmpty ? nil : queue.removeFirst() }
    var ended: Bool { lock.lock(); defer { lock.unlock() }; return done && queue.isEmpty }
    func stop() { handle.readabilityHandler = nil }
}
#endif
