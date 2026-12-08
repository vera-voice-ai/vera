import Foundation
import Security

/// Credentials for the owner's Cloudflare protected core endpoint: the Access service token (typed by the owner) and
/// Hermes' session token (from the core). Kept as Vera keeps her other secrets on the Mac — a file in her data folder,
/// readable by the owner only (`core-access.json`, 0600; the SSH key in `core-ssh/` lives the same way). Not the
/// Keychain: an item there is bound to the signature of the program that made it, so every rebuild of Vera asked the
/// owner for his password again (2026-11-28…30). Never logged or printed.
public struct CoreAccessCredentials: Sendable, Equatable {
    public let clientId: String
    public let clientSecret: String
    public let hermesToken: String?

    public init(clientId: String, clientSecret: String, hermesToken: String? = nil) {
        self.clientId = clientId
        self.clientSecret = clientSecret
        self.hermesToken = hermesToken
    }

    public static func file(dataRoot: URL) -> URL { dataRoot.appending(path: "core-access.json") }

    public static func load(dataRoot: URL) -> CoreAccessCredentials? {
        if let data = try? Data(contentsOf: file(dataRoot: dataRoot)) { return decode(data) }
        return migrateFromKeychain(dataRoot: dataRoot)
    }

    @discardableResult
    public func save(dataRoot: URL) -> Bool {
        var values: [String: String] = ["id": clientId, "secret": clientSecret]
        if let hermesToken, !hermesToken.isEmpty { values["hermes"] = hermesToken }
        guard let data = try? JSONEncoder().encode(values) else { return false }
        let url = Self.file(dataRoot: dataRoot)
        let tmp = dataRoot.appending(path: ".core-access.json.tmp")
        let fm = FileManager.default
        try? fm.createDirectory(at: dataRoot, withIntermediateDirectories: true)
        // Created private, then moved into place: the secret is never readable by others, not even for a moment.
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return false }
        do {
            _ = try fm.replaceItemAt(url, withItemAt: tmp)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            try? fm.removeItem(at: tmp)
            return false
        }
    }

    public func savingHermesToken(_ token: String, dataRoot: URL) -> Bool {
        CoreAccessCredentials(clientId: clientId, clientSecret: clientSecret, hermesToken: token).save(dataRoot: dataRoot)
    }

    public static func clear(dataRoot: URL) {
        try? FileManager.default.removeItem(at: file(dataRoot: dataRoot))
    }

    static func decode(_ data: Data) -> CoreAccessCredentials? {
        guard let values = try? JSONDecoder().decode([String: String].self, from: data),
              let id = values["id"], !id.isEmpty, let secret = values["secret"], !secret.isEmpty else { return nil }
        return CoreAccessCredentials(clientId: id, clientSecret: secret, hermesToken: values["hermes"])
    }

    // MARK: Once: from the Keychain, where 2026-11-27…30 builds kept it

    private static var keychainQuery: [String: Any] { [kSecClass as String: kSecClassGenericPassword,
                                                       kSecAttrService as String: "space.vera.v03.core-access",
                                                       kSecAttrAccount as String: "core-access"] }

    /// Moves the old Keychain item into the file and deletes it there, so the Keychain is never asked again. Tried once
    /// per data folder (a marker file), whether or not there was an item.
    private static func migrateFromKeychain(dataRoot: URL) -> CoreAccessCredentials? {
        let marker = dataRoot.appending(path: ".core-access-keychain-moved")
        guard !FileManager.default.fileExists(atPath: marker.path) else { return nil }
        FileManager.default.createFile(atPath: marker.path, contents: Data())
        var query = keychainQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
              let found = decode(data), found.save(dataRoot: dataRoot) else { return nil }
        SecItemDelete(keychainQuery as CFDictionary)
        return found
    }
}
