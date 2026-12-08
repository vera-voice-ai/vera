import Foundation
import Observation
import SwiftUI
import HermesBridge
import VeraKit

/// What this Mac keeps for Vera, measured in Vera's own data folder (its memory card on the board — each device has
/// its own: the core's memory is on Vera-core, the phone's on the iPhone's tile). Every five minutes, off the main
/// thread. Nothing outside Vera's folder is looked at.
@MainActor @Observable
final class MacStorage {
    struct Reading: Equatable {
        /// Music Vera downloaded and the owner's own library here.
        var music: Int64 = 0
        /// The nightly copies of the core (scripts/core-backup.sh).
        var backups: Int64 = 0
        var backupCount = 0
        var lastBackup: (ok: Bool, at: Date, note: String)?
        /// Hermes' data from the time it lived on this Mac (kept as the fallback; not used while the core is on the server).
        var oldCore: Int64 = 0
        /// The rest: the browser profile, the ears' and the phone's journals, settings.
        var other: Int64 = 0
        /// Free on this Mac's disk.
        var free: Int64 = 0
        /// The music conveyor (scripts/music-pull.sh): the last take from the server's buffer and what waits there.
        var pull: (ok: Bool, at: Date, files: Int, bufferFiles: Int, bufferBytes: Int64, note: String)?
        var measured = false

        static func == (a: Reading, b: Reading) -> Bool {
            a.music == b.music && a.backups == b.backups && a.backupCount == b.backupCount && a.oldCore == b.oldCore
                && a.other == b.other && a.free == b.free && a.measured == b.measured
                && a.lastBackup?.at == b.lastBackup?.at && a.lastBackup?.ok == b.lastBackup?.ok
                && a.pull?.at == b.pull?.at
        }
    }

    private(set) var reading = Reading()
    let dataRoot: URL
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var pullTask: Task<Void, Never>?
    /// A run of the conveyor that really brought files (a new `at` with `files > 0`): the board's music line.
    @ObservationIgnored var onDelivery: ((Int) -> Void)?

    init(dataRoot: URL) {
        self.dataRoot = dataRoot
        reading.pull = Self.readPull(dataRoot)
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let root = self.dataRoot
                self.reading = await Task.detached(priority: .utility) { Self.measure(root) }.value
                try? await Task.sleep(for: .seconds(300))
            }
        }
        // The conveyor's status is one small file, written every 10 minutes: looked at every 20 s, so a delivery
        // shows on the board when it happens. The first look only learns where things stand.
        pullTask = Task { [weak self] in
            var seen: Date?
            var first = true
            while !Task.isCancelled {
                guard let self else { return }
                if let p = Self.readPull(self.dataRoot) {
                    if p.at != self.reading.pull?.at { self.reading.pull = p }
                    if !first, p.at != seen, p.files > 0 { self.onDelivery?(p.files) }
                    seen = p.at
                }
                first = false
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    nonisolated static func readPull(_ root: URL) -> (ok: Bool, at: Date, files: Int, bufferFiles: Int, bufferBytes: Int64, note: String)? {
        guard let data = try? Data(contentsOf: root.appending(path: "music-pull.json")),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let at = o["at"] as? Double else { return nil }
        return ((o["ok"] as? Bool) ?? false, Date(timeIntervalSince1970: at), (o["files"] as? Int) ?? 0,
                (o["buffer_files"] as? Int) ?? 0, Int64((o["buffer_bytes"] as? Int) ?? 0), (o["note"] as? String) ?? "")
    }

    nonisolated static func measure(_ root: URL) -> Reading {
        let fm = FileManager.default
        func size(_ url: URL) -> Int64 {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
            if !isDir.boolValue { return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
            var sum: Int64 = 0
            if let e = fm.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) {
                for case let f as URL in e {
                    let v = try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
                    if v?.isRegularFile == true { sum += Int64(v?.totalFileAllocatedSize ?? 0) }
                }
            }
            return sum
        }
        var r = Reading()
        let soulseek = root.appending(path: "hermes/workspace/soulseek")
        r.music = size(soulseek) + size(root.appending(path: "music"))
        let backups = root.appending(path: "backups")
        r.backups = size(backups)   // hard links counted once per snapshot by allocation — an upper bound
        let core = backups.appending(path: "core")
        r.backupCount = ((try? fm.contentsOfDirectory(atPath: core.path)) ?? []).filter { $0.hasPrefix("20") }.count
        if let data = try? Data(contentsOf: core.appending(path: "last.json")),
           let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let at = o["at"] as? Double {
            r.lastBackup = ((o["ok"] as? Bool) ?? false, Date(timeIntervalSince1970: at), (o["note"] as? String) ?? "")
        }
        r.pull = readPull(root)
        r.oldCore = max(0, size(root.appending(path: "hermes")) - size(soulseek))
        let all = size(root)
        r.other = max(0, all - r.music - r.backups - r.oldCore)
        r.free = Int64((try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0)
        r.measured = true
        return r
    }
}

/// «Память Мака» — the card in the MacBook's band.
struct MacStorageTile: View {
    let storage: MacStorage
    var coreOnServer: Bool
    /// Vera's data folder on this Mac — where all of the above lives.
    var dataRoot: URL

    var body: some View {
        let r = storage.reading
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(Theme.memory).frame(width: 8, height: 8)
                Text("Память Мака").font(.system(size: 14, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.95))
                Text("что Вера держит здесь").font(.mono(8.5)).foregroundStyle(.white.opacity(0.45))
                Spacer()
                if r.measured { Text("свободно \(DataUsage.bytes(r.free))").font(.mono(8.5)).foregroundStyle(.white.opacity(0.55)) }
                // The folder itself — in the button's tooltip: a line of its own did not fit the card's place.
                SettingsButton(text: "в Finder", icon: "folder", size: 8) { NSWorkspace.shared.activateFileViewerSelecting([dataRoot]) }
                    .help(dataRoot.path(percentEncoded: false).replacingOccurrences(of: NSHomeDirectory(), with: "~"))
            }
            if !r.measured {
                Text("считаю…").font(.mono(9)).foregroundStyle(.white.opacity(0.45))
            } else {
                // Two columns: what is ours here (music, the conveyor) on the left, the rest on the right.
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        row("музыка", DataUsage.bytes(r.music), Theme.session)
                        if coreOnServer { row("с сервера", pullLine(r), r.pull.map { $0.ok && Date().timeIntervalSince($0.at) < 3600 } == true ? Theme.ok : Theme.warn) }
                        row("бэкап ядра", backupLine(r), r.lastBackup.map { $0.ok && Date().timeIntervalSince($0.at) < 36 * 3600 } == true ? Theme.ok : Theme.warn)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 4) {
                        if r.oldCore > 0 {
                            row(coreOnServer ? "ядро (запас)" : "ядро — Hermes", DataUsage.bytes(r.oldCore), .white.opacity(0.6))
                        }
                        row("прочее", DataUsage.bytes(r.other), .white.opacity(0.5))
                            .help("браузер, журналы ушей и телефона")
                    }
                    .frame(width: 170, alignment: .leading)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .partFrame(Theme.memory)
    }

    /// The conveyor: when the Mac last took music from the server's buffer and what still waits there.
    private func pullLine(_ r: MacStorage.Reading) -> String {
        guard let p = r.pull else { return "ещё не забирала · scripts/music-pull-schedule.sh install" }
        let when = Format.ago(p.at.timeIntervalSince1970, now: Date())
        guard p.ok else { return "\(when): \(p.note)" }
        let waiting = p.bufferFiles > 0 ? " · в буфере \(p.bufferFiles) · \(DataUsage.bytes(p.bufferBytes))" : " · буфер пуст"
        return "\(when) · забрано \(p.files)\(waiting)"
    }

    private func backupLine(_ r: MacStorage.Reading) -> String {
        guard let b = r.lastBackup else { return "ещё не было · scripts/core-backup.sh" }
        let when = Format.ago(b.at.timeIntervalSince1970, now: Date())
        return b.ok ? "\(when) · снимков \(r.backupCount) · \(DataUsage.bytes(r.backups))" : "не удался \(when): \(b.note)"
    }

    private func row(_ k: String, _ v: String, _ c: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(k).font(.mono(8.5)).foregroundStyle(.white.opacity(0.5)).frame(width: 74, alignment: .leading)
            Text(v).font(.mono(9)).foregroundStyle(c).lineLimit(1)
        }
    }
}
