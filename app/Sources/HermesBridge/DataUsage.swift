import Foundation

/// What Vera's Hermes keeps on disk, measured where it really lies (`<data>/hermes`): the conversation store
/// (`state.db`), long-term memory (`memories/`), installed skills (`skills/`), logs, and our pulse journal.
public struct DataUsage: Sendable, Equatable {
    public var total: Int64 = 0
    public var conversations: Int64 = 0      // state.db (+ -wal)
    public var memoryFiles = 0
    public var memoryBytes: Int64 = 0
    /// Entries in each memory file (`MEMORY.md` — what Hermes remembers, `USER.md` — about the owner), split by «§».
    public var memoryEntries: [String: Int] = [:]
    public var skillDirs = 0
    public var logs: Int64 = 0
    public var pulse: Int64 = 0
    public var measured = false

    public init() {}

    /// Walks `hermesHome` once; cheap enough every half minute for a home of a few hundred MB.
    public static func scan(hermesHome: URL) -> DataUsage {
        var u = DataUsage()
        let fm = FileManager.default
        func size(_ url: URL) -> Int64 {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
            if !isDir.boolValue { return Int64((try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0) }
            var sum: Int64 = 0
            if let e = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
                for case let f as URL in e {
                    let v = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                    if v?.isRegularFile == true { sum += Int64(v?.fileSize ?? 0) }
                }
            }
            return sum
        }
        u.total = size(hermesHome)
        u.conversations = size(hermesHome.appending(path: "state.db")) + size(hermesHome.appending(path: "state.db-wal"))
        let memories = hermesHome.appending(path: "memories")
        let md = ((try? fm.contentsOfDirectory(atPath: memories.path)) ?? []).filter { !$0.hasPrefix(".") && $0.hasSuffix(".md") }
        u.memoryFiles = md.count
        for n in md {
            let text = (try? String(contentsOf: memories.appending(path: n), encoding: .utf8)) ?? ""
            u.memoryEntries[n] = text.components(separatedBy: "§").filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
        }
        u.memoryBytes = size(memories)
        u.skillDirs = ((try? fm.contentsOfDirectory(atPath: hermesHome.appending(path: "skills").path)) ?? []).filter { !$0.hasPrefix(".") }.count
        u.logs = size(hermesHome.appending(path: "logs"))
        u.pulse = size(hermesHome.appending(path: "vera-pulse"))
        u.measured = true
        return u
    }

    public static func bytes(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }
}

public extension DataUsage {
    /// «память 12 · о тебе 5» — the entries, not the files.
    var memoryLine: String {
        let parts = memoryEntries.sorted { $0.key < $1.key }.map { n, c in "\(n == "USER.md" ? "о тебе" : n == "MEMORY.md" ? "память" : n) \(c)" }
        return parts.isEmpty ? "памяти нет" : parts.joined(separator: " · ")
    }
}
