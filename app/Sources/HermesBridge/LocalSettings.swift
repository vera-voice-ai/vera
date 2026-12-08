import Foundation

/// The owner's own values for this install — what must not live in the code: the owner's name (for the agent's
/// context), server SSH host and server HTTPS gateway host. `<Vera data>/local.json`:
/// `{"owner": "Имя", "core_server": "root@server.example.com", "core_gateway": "core.example.com"}`.
/// Missing file or keys — the defaults: «владелец», no server. Other keys in the file are kept as they are.
public struct LocalSettings: Equatable, Sendable {
    public var owner: String?
    public var coreServer: String?
    public var coreGateway: String?

    public init(owner: String? = nil, coreServer: String? = nil, coreGateway: String? = nil) {
        self.owner = owner
        self.coreServer = coreServer
        self.coreGateway = coreGateway
    }

    public static func file(dataRoot: URL) -> URL { dataRoot.appending(path: "local.json") }

    public static func load(dataRoot: URL) -> LocalSettings {
        guard let data = try? Data(contentsOf: file(dataRoot: dataRoot)) else { return LocalSettings() }
        return parse(data)
    }

    public static func parse(_ data: Data) -> LocalSettings {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return LocalSettings() }
        func text(_ key: String) -> String? {
            guard let s = (obj[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
            return s
        }
        return LocalSettings(owner: text("owner"), coreServer: text("core_server"),
                             coreGateway: text("core_gateway"))
    }

    /// Persists the non-secret HTTPS hostname of the core's gateway (its Webapp listener behind the tunnel) in local.json.
    @discardableResult
    public static func saveCoreGateway(_ host: String, dataRoot: URL) -> Bool {
        let value = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.contains("://"), !value.contains("/"), !value.contains("?") else { return false }
        var object = ((try? Data(contentsOf: file(dataRoot: dataRoot)))
                      .flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] ?? [:]
        if value.isEmpty { object.removeValue(forKey: "core_gateway") }
        else { object["core_gateway"] = value }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else { return false }
        let url = file(dataRoot: dataRoot)
        do {
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch { return false }
    }
}
