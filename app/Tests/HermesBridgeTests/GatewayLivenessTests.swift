import Foundation
import Network
import Testing
@testable import HermesBridge

/// Offline, on loopback: a line that stays open but answers nothing (a WebSocket through a tunnel whose far end is
/// gone) must not pass for «connected» — the client notices by its pings, closes it and says so, so the board dials
/// again. Before, every call waited out its timeout and the owner's presses in «Дела» never reached the core.
struct GatewayLivenessTests {
    /// A WebSocket server that completes the handshake and then never sends a frame.
    final class SilentServer: @unchecked Sendable {
        let listener: NWListener
        private var connections: [NWConnection] = []
        private let queue = DispatchQueue(label: "silent-ws")

        init() throws {
            let params = NWParameters.tcp
            params.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: params)
            listener.newConnectionHandler = { [weak self] c in
                guard let self else { return }
                self.queue.async { self.connections.append(c) }
                c.start(queue: self.queue)
                self.drain(c)
            }
        }

        /// Reads (and drops) what the client sends, so its frames leave — the far end simply never answers.
        private func drain(_ c: NWConnection) {
            c.receiveMessage { [weak self] _, _, _, error in
                if error == nil { self?.drain(c) }
            }
        }

        func start() async throws -> UInt16 {
            let ready = AsyncStream<UInt16?>.makeStream()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: ready.continuation.yield(self.listener.port?.rawValue)
                case .failed, .cancelled: ready.continuation.yield(nil)
                default: break
                }
            }
            listener.start(queue: queue)
            for await port in ready.stream { if let port { return port }; break }
            throw CancellationError()
        }

        func stop() {
            listener.cancel()
            queue.sync { connections.forEach { $0.cancel() } }
        }
    }

    @Test func silentLineIsClosedAndReported() async throws {
        let server = try SilentServer()
        let port = try await server.start()
        defer { server.stop() }
        let client = GatewayClient(pingEvery: .milliseconds(300), pingMisses: 2)
        try await client.connect(url: URL(string: "ws://127.0.0.1:\(port)/api/ws")!, protocols: ["hermes-gateway-v1"], headers: [:])

        // The owner's press, waiting on the dead line: it must end when the line is dropped, not hang on.
        async let press: Result<JSONValue, Error> = {
            do { return .success(try await client.call("plugin.vera-cases.answer", timeout: .seconds(30))) }
            catch { return .failure(error) }
        }()

        let closed = await withTaskGroup(of: String?.self) { group in
            group.addTask {
                for await frame in client.incoming { if case .closed(let reason) = frame { return reason } }
                return nil
            }
            group.addTask { try? await Task.sleep(for: .seconds(10)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        #expect(closed == "шлюз не отвечает на пинг")

        guard case .failure(let error) = await press, case GatewayClient.CallError.closed = error else {
            Issue.record("the waiting call should fail as closed, not wait out its 30 s"); return
        }
        // And the client knows it is down: a new call fails at once instead of waiting.
        await #expect(throws: GatewayClient.CallError.self) { _ = try await client.call("gateway.ping", timeout: .seconds(5)) }
    }
}
