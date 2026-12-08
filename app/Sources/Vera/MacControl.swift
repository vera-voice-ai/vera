import AppKit
import ApplicationServices
import AudioToolbox
import CoreAudio
import Foundation
import HermesBridge
import IOKit.ps

/// The Mac's hands for its own settings (`MacAction`): by voice («Вера, звук тише») and for the core (`mac_control`).
/// Mechanics only, each through what macOS has for it:
/// - sound — CoreAudio, the default output device's main volume and mute;
/// - screen off, sleep — the system's `pmset`; lock — the login window's own call (private, falls back to screen off);
/// - media keys for any app — posted key events (needs «Универсальный доступ», asked at launch);
/// - dark / light — System Events (needs control of it, asked at launch);
/// - display brightness, keyboard backlight — Apple's private DisplayServices / CoreBrightness: no public API exists, so
///   they may stop working on a new macOS; then the answer says so;
/// - «не беспокоить» — the owner's shortcuts «Вера: не беспокоить» / «Вера: можно беспокоить» (Focus has no API);
/// - open — an app from /Applications, /System/Applications or ~/Applications by its shown name.
enum MacControl {
    struct Outcome: Sendable { let ok: Bool; let text: String; let spoken: Bool }

    static func run(_ action: MacAction, app: String? = nil, value: Double? = nil) -> Outcome {
        switch action {
        case .volumeUp: return volume(by: value.map { $0 / 100 } ?? 0.1)
        case .volumeDown: return volume(by: -(value.map { $0 / 100 } ?? 0.1))
        case .mute: return setMute(true)
        case .unmute: return setMute(false)
        case .screenOff: return pmset("displaysleepnow", "экран погашен")
        case .lock: return lock()
        case .sleep: return pmset("sleepnow", "Мак засыпает")
        case .time:
            let f = DateFormatter(); f.locale = Locale(identifier: "ru_RU"); f.dateFormat = "H:mm"
            return .init(ok: true, text: "Сейчас \(f.string(from: Date())).", spoken: true)
        case .date:
            let f = DateFormatter(); f.locale = Locale(identifier: "ru_RU"); f.dateFormat = "EEEE, d MMMM"
            return .init(ok: true, text: "Сегодня \(f.string(from: Date())).", spoken: true)
        case .battery: return battery()
        case .playPause: return mediaKey(16, "пауза / играть")
        case .next: return mediaKey(17, "следующий трек")
        case .previous: return mediaKey(18, "предыдущий трек")
        case .brightnessUp: return brightness(by: value.map { $0 / 100 } ?? 0.1)
        case .brightnessDown: return brightness(by: -(value.map { $0 / 100 } ?? 0.1))
        case .keyboardUp: return keyboard(by: value.map { $0 / 100 } ?? 0.25)
        case .keyboardDown: return keyboard(by: -(value.map { $0 / 100 } ?? 0.25))
        case .dark: return appearance(dark: true)
        case .light: return appearance(dark: false)
        case .focusOn: return shortcut(focusOn)
        case .focusOff: return shortcut(focusOff)
        case .open: return open(app ?? "")
        }
    }

    // MARK: Sound

    private static func outputDevice() -> AudioObjectID? {
        var id = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr ? id : nil
    }

    private static func volume(by delta: Double) -> Outcome {
        guard let dev = outputDevice() else { return .init(ok: false, text: "нет устройства вывода звука", spoken: false) }
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                              mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var v = Float32(0), size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &v) == noErr else {
            return .init(ok: false, text: "у этого устройства громкость не меняется", spoken: false)
        }
        var new = Float32(min(1, max(0, Double(v) + delta)))
        guard AudioObjectSetPropertyData(dev, &addr, 0, nil, size, &new) == noErr else {
            return .init(ok: false, text: "громкость не изменилась", spoken: false)
        }
        if new > 0 { _ = setMute(false) }
        return .init(ok: true, text: "громкость \(Int((new * 100).rounded()))%", spoken: false)
    }

    private static func setMute(_ on: Bool) -> Outcome {
        guard let dev = outputDevice() else { return .init(ok: false, text: "нет устройства вывода звука", spoken: false) }
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
                                              mElement: kAudioObjectPropertyElementMain)
        var m = UInt32(on ? 1 : 0)
        let ok = AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m) == noErr
        return .init(ok: ok, text: ok ? (on ? "звук выключен" : "звук включён") : "звук не переключился", spoken: false)
    }

    // MARK: Screen, sleep, lock

    private static func pmset(_ arg: String, _ done: String) -> Outcome {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = [arg]
        do { try p.run(); return .init(ok: true, text: done, spoken: false) }
        catch { return .init(ok: false, text: "pmset: \(error.localizedDescription)", spoken: false) }
    }

    private static func lock() -> Outcome {
        typealias Lock = @convention(c) () -> Int32
        if let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let sym = dlsym(h, "SACLockScreenImmediate") {
            _ = unsafeBitCast(sym, to: Lock.self)()
            return .init(ok: true, text: "экран заблокирован", spoken: false)
        }
        return pmset("displaysleepnow", "экран погашен (блокировка — по настройке пароля после сна)")
    }

    // MARK: Battery

    private static func battery() -> Outcome {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef],
              let first = list.first,
              let d = IOPSGetPowerSourceDescription(info, first)?.takeUnretainedValue() as? [String: Any],
              let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else {
            return .init(ok: true, text: "Батареи нет — Мак от сети.", spoken: true)
        }
        let pct = Int((Double(cur) / Double(max) * 100).rounded())
        let charging = (d[kIOPSIsChargingKey] as? Bool) == true
        return .init(ok: true, text: "Заряд \(pct) процентов\(charging ? ", заряжается" : "").", spoken: true)
    }

    // MARK: Media keys (any app)

    private static func mediaKey(_ key: Int32, _ what: String) -> Outcome {
        guard AXIsProcessTrusted() else {
            return .init(ok: false, text: "нет «Универсального доступа» для Веры — медиа-клавиши не нажать", spoken: false)
        }
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
            let data1 = Int((key << 16) | ((down ? 0xa : 0xb) << 8))
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                               context: nil, subtype: 8, data1: data1, data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
        }
        return .init(ok: true, text: what, spoken: false)
    }

    // MARK: Appearance

    private static func appearance(dark: Bool) -> Outcome {
        let src = "tell application \"System Events\" to tell appearance preferences to set dark mode to \(dark)"
        var err: NSDictionary?
        NSAppleScript(source: src)?.executeAndReturnError(&err)
        if let err { return .init(ok: false, text: "тема не переключилась: \(err[NSAppleScript.errorMessage] ?? "нет разрешения на «Системные события»")", spoken: false) }
        return .init(ok: true, text: dark ? "тёмная тема" : "светлая тема", spoken: false)
    }

    // MARK: Brightness (private DisplayServices) and keyboard backlight (private CoreBrightness)

    private static func brightness(by delta: Double) -> Outcome {
        typealias Get = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
        typealias Set = @convention(c) (UInt32, Float) -> Int32
        guard let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY),
              let g = dlsym(h, "DisplayServicesGetBrightness"), let s = dlsym(h, "DisplayServicesSetBrightness") else {
            return .init(ok: false, text: "яркость: этой функции macOS больше нет", spoken: false)
        }
        let display = CGMainDisplayID()
        var b: Float = 0
        guard unsafeBitCast(g, to: Get.self)(display, &b) == 0 else {
            return .init(ok: false, text: "яркость этого экрана не меняется (внешний монитор?)", spoken: false)
        }
        let new = Float(min(1, max(0.02, Double(b) + delta)))
        _ = unsafeBitCast(s, to: Set.self)(display, new)
        return .init(ok: true, text: "яркость \(Int((new * 100).rounded()))%", spoken: false)
    }

    private static func keyboard(by delta: Double) -> Outcome {
        _ = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)
        guard let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else {
            return .init(ok: false, text: "подсветка: этой функции macOS больше нет", spoken: false)
        }
        let client = cls.init()
        let ids = client.perform(NSSelectorFromString("copyKeyboardBacklightIDs"))?.takeUnretainedValue() as? [NSNumber]
        guard let id = ids?.first?.uint64Value else { return .init(ok: false, text: "у этого Мака нет подсветки клавиатуры", spoken: false) }
        typealias Get = @convention(c) (AnyObject, Selector, UInt64) -> Float
        typealias Set = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
        let getSel = NSSelectorFromString("brightnessForKeyboard:"), setSel = NSSelectorFromString("setBrightness:forKeyboard:")
        guard let gm = class_getInstanceMethod(cls, getSel), let sm = class_getInstanceMethod(cls, setSel) else {
            return .init(ok: false, text: "подсветка: этой функции macOS больше нет", spoken: false)
        }
        let cur = unsafeBitCast(method_getImplementation(gm), to: Get.self)(client, getSel, id)
        let new = Float(min(1, max(0, Double(cur) + delta)))
        _ = unsafeBitCast(method_getImplementation(sm), to: Set.self)(client, setSel, new, id)
        return .init(ok: true, text: "подсветка \(Int((new * 100).rounded()))%", spoken: false)
    }

    // MARK: Focus — through the owner's shortcuts

    static let focusOn = "Вера: не беспокоить"
    static let focusOff = "Вера: можно беспокоить"

    private static func shortcut(_ name: String) -> Outcome {
        let p = Process(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        p.arguments = ["run", name]
        p.standardError = err; p.standardOutput = FileHandle.nullDevice
        do { try p.run() } catch { return .init(ok: false, text: "Команды не запустились: \(error.localizedDescription)", spoken: false) }
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            return .init(ok: false, text: "Нет команды «\(name)» в приложении «Команды» — сделай её: «Задать фокус».", spoken: true)
        }
        return .init(ok: true, text: name, spoken: false)
    }

    // MARK: Apps

    /// The apps on this Mac by their shown names, as the owner says them («телеграм», «сафари»): the name as it is,
    /// or its Latin spelling from Russian letters.
    private static func open(_ spoken: String) -> Outcome {
        let want = spoken.trimmingCharacters(in: .whitespaces)
        guard !want.isEmpty else { return .init(ok: false, text: "какое приложение открыть?", spoken: true) }
        let keys = [want, latin(want)]
        let fm = FileManager.default
        let dirs = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                    fm.homeDirectoryForCurrentUser.appending(path: "Applications").path]
        var best: URL?
        for dir in dirs {
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where name.hasSuffix(".app") {
                let url = URL(fileURLWithPath: dir).appending(path: name)
                let shown = MacAction.words(fm.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")).joined(separator: " ")
                let plain = MacAction.words(String(name.dropLast(4))).joined(separator: " ")
                if keys.contains(shown) || keys.contains(plain) { best = url; break }
                if best == nil, keys.contains(where: { !$0.isEmpty && (shown.hasPrefix($0) || plain.hasPrefix($0)) }) { best = url }
            }
            if let best, keys.contains(MacAction.words(fm.displayName(atPath: best.path)).joined(separator: " ")) { break }
        }
        guard let best else { return .init(ok: false, text: "Не нашла приложение «\(want)».", spoken: true) }
        NSWorkspace.shared.openApplication(at: best, configuration: .init())
        return .init(ok: true, text: "открываю \(fm.displayName(atPath: best.path))", spoken: false)
    }

    /// «телеграм» → «telegram»: a plain letter-for-letter Latin spelling, for apps named in Latin.
    static func latin(_ s: String) -> String {
        let map: [Character: String] = ["а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ж": "zh", "з": "z", "и": "i",
                                        "й": "y", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r", "с": "s",
                                        "т": "t", "у": "u", "ф": "f", "х": "h", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "sch",
                                        "ъ": "", "ы": "y", "ь": "", "э": "e", "ю": "yu", "я": "ya"]
        return s.map { map[$0] ?? String($0) }.joined()
    }

    // MARK: Permissions — asked once at launch

    /// «Универсальный доступ» (media keys) and control of System Events (the theme): macOS shows its own dialogs now, at
    /// launch, not in the middle of a command. Once given they stay (the box is signed by one team).
    static func askPermissions() {
        if !AXIsProcessTrusted() {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
        DispatchQueue.global(qos: .utility).async {
            var err: NSDictionary?
            NSAppleScript(source: "tell application \"System Events\" to get dark mode of appearance preferences")?
                .executeAndReturnError(&err)
        }
    }
}
