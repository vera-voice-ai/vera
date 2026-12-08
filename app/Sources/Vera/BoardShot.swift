import AppKit
import Foundation
import ScreenCaptureKit
import SwiftUI

/// Snapshots of the board of the running Vera — for the owner (the «СНИМОК» button in the header: saved and copied to
/// the clipboard) and for an agent working on Vera (`Vera --shot [file.png] [--full]` from the terminal: asks the
/// running app and prints where the file is).
///
/// The window as it is on screen, through ScreenCaptureKit (the sphere is Metal: a plain view capture would show a
/// black spot) — it needs «Запись экрана» for Vera once, granted by the owner in macOS. Without it, or with `--full`,
/// the whole board is drawn instead (all of it, not only what is in the window; text fields come out as plain plates).
enum BoardShot {
    static let request = Notification.Name("space.vera.v03.board-shot")
    static let windowTitle = "Vera v0.3"

    /// `<Vera data>/shots/board-<time>.png`.
    static func defaultFile(dataRoot: URL) -> URL {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd-HHmmss"
        return dataRoot.appending(path: "shots").appending(path: "board-\(f.string(from: Date())).png")
    }

    // MARK: In the running app

    /// Listens for `Vera --shot` (a distributed notification with the file's path).
    @MainActor static func listen(full render: @escaping @MainActor (URL) -> Bool) {
        DistributedNotificationCenter.default().addObserver(forName: request, object: nil, queue: .main) { n in
            let path = n.userInfo?["path"] as? String
            let full = (n.userInfo?["full"] as? String) == "1"
            MainActor.assumeIsolated {
                guard let path else { return }
                Task { _ = await take(to: URL(filePath: path), full: full, render: render) }
            }
        }
    }

    /// The window (or the whole board) into `url`; how it was taken, or nil when it failed.
    @MainActor static func take(to url: URL, full: Bool, render: @MainActor (URL) -> Bool) async -> String? {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !full, let image = await window(), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
           (try? png.write(to: url)) != nil {
            return "окно"
        }
        return render(url) ? (full ? "вся доска" : "вся доска (нет разрешения «Запись экрана» — снимок окна недоступен)") : nil
    }

    /// The board's window as on screen, at the display's scale; nil without the permission or the window.
    @MainActor static func window() async -> CGImage? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else { return nil }
        let pid = ProcessInfo.processInfo.processIdentifier
        guard let w = content.windows.first(where: { $0.owningApplication?.processID == pid && $0.title == windowTitle }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: w)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int(w.frame.width * scale)
        config.height = Int(w.frame.height * scale)
        config.showsCursor = false
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Puts the PNG on the clipboard (the button: paste it straight into a chat).
    static func copy(_ url: URL) {
        guard let image = NSImage(contentsOf: url) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }

    // MARK: From the terminal

    /// `Vera --shot [file.png] [--full]`: asks the running Vera, waits for the file, prints its path. 0 — done.
    static func ask(path: String?, full: Bool) -> Int32 {
        let env = ProcessInfo.processInfo.environment
        let dataRoot = env["VERA_DATA_ROOT"].flatMap { $0.isEmpty ? nil : URL(filePath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Vera03")
        let url = path.map { URL(filePath: $0) } ?? defaultFile(dataRoot: dataRoot)
        try? FileManager.default.removeItem(at: url)
        DistributedNotificationCenter.default().postNotificationName(
            request, object: nil, userInfo: ["path": url.path, "full": full ? "1" : "0"], deliverImmediately: true)
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int), size > 0 {
                Thread.sleep(forTimeInterval: 0.3)   // the last bytes
                print(url.path)
                return 0
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        FileHandle.standardError.write(Data("Вера не ответила за 20 с — она запущена? (без окна снимок: Vera --snapshot файл.png)\n".utf8))
        return 1
    }
}
