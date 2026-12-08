import AppKit
import SwiftUI
import HermesBridge
import VeraEars

/// `Vera [--mute] [--snapshot <file.png> [--wait <seconds>]]`
///   --mute       no gateway attach, no pulse journal: the bare board.
///   --snapshot   draw the board off-screen to PNG and quit (no window, no Screen Recording permission).
///   --wait       with --snapshot and without --mute: seconds of live data to gather first (default 4).
///   --snapshot-setup <file.png>  with --snapshot: also draw the «Настройка» window.
///   --snapshot-flows             with --snapshot: one dot on every line (checks the drawing only).
///   --snapshot-fit               with --snapshot: print every board card whose content is taller than its place.
///   --snapshot-kit <file.png>    with --snapshot: also draw the UI kit window (VeraKit's parts in their states).
///   --snapshot-cases <file.png>  with --snapshot: also draw the «Дела» window (with --snapshot-flows — a sample report).
///   --say <text> --series-dir <dir> [--shots N]  with --snapshot: send one real message to the main session and
///                                snapshot the board every 0.7 s while the agent works (a live run for the record).
///   --hear <file.wav>  run the ears on a recording, as if it came from the microphone,
///                                and print what was heard and how long it took (both engines when none is given).
///   --transcribe <file>          a voice message → text on stdout with GigaAM (for Hermes' vera-ears plugin).
///   --transcribe-words <file>    a recording → phrases and words with their times, JSON on stdout (dubbing: lips and cues).
///   --browser <open|show|hide|close|status>   Vera's browser on the Mac, one sentence on stdout (plugin vera-mac).
///   --video-inbox | --video-transcribe <name> | --video-render <name> --keep <0-4,6|all> [--frame auto|crop|fit] [--no-captions]
///                                the owner's shorts in ~/Movies/Шортсы Веры (the same hands as plugin vera-mac), text on stdout.
///   --studio heroes | --studio hero <hero.json> | --studio render|anim <name> <project.json> | --studio status <name>
///   --studio pictures <name> <job.json>  a series in the background; the running Vera sends each picture to Telegram
///                                the Mac's studio (plugin vera-mac, mac_studio) by hand, text on stdout.
///   --frames <page.html> <dir> <count>   a page that draws itself by frame number → 00000.jpg… (the studio's «Линия»).
///   --mac-core                   Hermes inside the app even when the core is on the owner's server (debugging).
let arguments = CommandLine.arguments

func argument(_ name: String) -> String? {
    guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
    return arguments[i + 1]
}

let muted = arguments.contains("--mute")

if arguments.contains("--shot") {
    // A snapshot of the running Vera's board: `Vera --shot [file.png] [--full]`.
    let p = argument("--shot").flatMap { $0.hasPrefix("--") ? nil : $0 }
    exit(BoardShot.ask(path: p, full: arguments.contains("--full")))
}
if let text = argument("--mouth-check") {
    exit(MouthCheck.run(text: text))
}
if arguments.contains("--mic-check") {
    exit(MicCheck.run(seconds: argument("--mic-check").flatMap(Double.init) ?? 5, music: argument("--music").map { URL(filePath: $0) },
                      voice: argument("--voice")))
}
// For Hermes' vera-ears plugin: a voice message → text on stdout (GigaAM from the box). Nothing else is printed there.
if let path = argument("--transcribe") {
    guard let runtime = EarsRuntime.resolve() else { FileHandle.standardError.write(Data("ушей нет в коробке\n".utf8)); exit(2) }
    do {
        print(try VoiceNote.transcribe(file: URL(filePath: path), runtime: runtime))
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8)); exit(1)
    }
}
// A recording → phrases and words with their times (the same timed ears as the video hands), JSON on stdout.
if let path = argument("--transcribe-words") {
    guard let runtime = EarsRuntime.resolve() else { FileHandle.standardError.write(Data("ушей нет в коробке\n".utf8)); exit(2) }
    do {
        let timed = try TimedTranscriber.transcribe(AudioInput.readFile(URL(filePath: path)), runtime: runtime)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.withoutEscapingSlashes]
        print(String(decoding: try encoder.encode(timed), as: UTF8.self))
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8)); exit(1)
    }
}
if let action = argument("--browser") {
    let browser = MainActor.assumeIsolated { MacBrowser(dataRoot: HermesRuntime.resolve().dataRoot) }
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var result = (false, "")
    Task { @MainActor in result = await browser.act(action); done.signal() }
    while done.wait(timeout: .now() + 0.05) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    print(result.1)
    exit(result.0 ? 0 : 1)
}
// The owner's shorts by hand — the same actions the core asks the Mac for through plugin vera-mac.
if arguments.contains("--video-inbox") || argument("--video-transcribe") != nil || argument("--video-render") != nil {
    do {
        if arguments.contains("--video-inbox") { print(VideoHands.inbox()) }
        else if let name = argument("--video-transcribe") { print(try VideoHands.transcribe(name)) }
        else if let name = argument("--video-render") {
            print(try VideoHands.render(name, keep: argument("--keep") ?? "all", frame: argument("--frame") ?? "auto",
                                        captions: !arguments.contains("--no-captions")))
        }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8)); exit(1)
    }
}
// The studio by hand — the same actions as mac_studio (render starts in the background; status follows it).
if let action = argument("--studio") {
    let rest = arguments.drop { $0 != "--studio" }.dropFirst(2).map { $0 }
    func json(_ path: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: URL(filePath: path))) }
    do {
        switch (action, rest.count) {
        case ("heroes", _): print(StudioHands.heroList())
        case ("hero", 1...): print(try StudioHands.hero(try json(rest[0]).object ?? [:]))
        case ("render", 2...): print(try StudioHands.render(rest[0], project: try json(rest[1])))
        case ("anim", 2...): print(try StudioHands.anim(rest[0], project: try json(rest[1])))
        case ("status", 1...): print(try StudioHands.status(rest[0]))
        case ("pictures", 2...): print(try StudioHands.pictures(rest[0], job: try json(rest[1])))
        default: throw VideoHands.Failure("--studio heroes | hero <hero.json> | render | anim <имя> <project.json> | pictures <имя> <job.json> | status <имя>")
        }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8)); exit(1)
    }
}
if let page = argument("--frames"), let i = arguments.firstIndex(of: "--frames"), i + 3 < arguments.count, let count = Int(arguments[i + 3]) {
    exit(WebFrames.run(page: URL(filePath: page), to: URL(filePath: arguments[i + 2]), count: count))
}
if arguments.contains("--stream-check") {
    exit(StreamCheck.run())
}
if let path = argument("--hear") {
    exit(HearCheck.run(file: URL(filePath: path), engines: argument("--engine").flatMap(EarsEngine.init(rawValue:)).map { [$0] } ?? EarsEngine.allCases))
}

if let path = argument("--snapshot") {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let wait = argument("--wait").flatMap(Double.init) ?? (muted ? 0 : 4)
    let setupPath = argument("--snapshot-setup")
    OverlayLayer.snapshotOpen = argument("--snapshot-layer").flatMap(OverlayLayer.Kind.init(rawValue:))
    FitCheck.on = arguments.contains("--snapshot-fit")
    Task { @MainActor in
        let model = BoardModel(muted: muted)
        let main = ChatModel(board: model, pinnedStore: model.runtime.dataRoot.appending(path: "main-session.json"))
        let voice = VoiceModel(chat: main)
        voice.speakReplies = false   // snapshots are silent
        voice.summary.attach()       // its state on the board, never an offer
        let phone = PhoneModel(board: model)   // what the phone told the core (plugin vera-phone)
        model.start()
        if !muted { phone.start() }
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        if !muted { await main.openPinned() }
        // Snapshot-only check of the drawing: one dot on every line, half-way. Never in a normal run.
        if arguments.contains("--snapshot-flows") {
            for c in FlowChannel.allCases { model.noteFlow(c, at: Date().addingTimeInterval(-FlowMonitor.flight / 2)) }
            DrawingSample.fill(board: model, voice: voice)
            model.cases.drawingSample()
        }
        var ok = Snapshot.write(ContentView(model: model, voice: voice, phone: phone, scrollable: false), to: URL(filePath: path))
        if FitCheck.on { print(FitCheck.report.isEmpty ? "всё влезает" : FitCheck.report) }
        if let musicPath = argument("--snapshot-music") {
            await voice.music.scan()
            if !muted { await voice.music.refreshCollection() }
            ok = Snapshot.write(MusicWindow(music: voice.music).frame(width: 590, height: 700).background(Theme.background), to: URL(filePath: musicPath)) && ok
        }
        if let casesPath = argument("--snapshot-cases") {
            if !muted { await model.cases.refresh() }
            if arguments.contains("--snapshot-flows") { model.cases.drawingSample() }
            ok = Snapshot.write(CasesPanel(cases: model.cases, scrollable: false).frame(width: CasesPanel.width, height: CasesPanel.height), to: URL(filePath: casesPath)) && ok
        }
        if let commandsPath = argument("--snapshot-commands") {
            ok = Snapshot.write(MacCommandsTile(voice: voice).frame(width: 760, height: 900).background(Theme.background),
                                to: URL(filePath: commandsPath)) && ok
        }
        if let kitPath = argument("--snapshot-kit") {
            ok = Snapshot.write(KitView(scrollable: false), to: URL(filePath: kitPath)) && ok
        }
        if let setupPath {
            let setup = SetupModel(board: model)
            await setup.load()
            ok = Snapshot.write(SetupView(setup: setup, scrollable: false), to: URL(filePath: setupPath)) && ok
        }
        // A live run for the record: one real message to the main session, the board snapshotted while the agent works.
        if let say = argument("--say"), let dir = argument("--series-dir") {
            await main.openPinned()
            await main.sendText(say)
            let shots = argument("--shots").flatMap(Int.init) ?? 30
            for i in 0..<shots {
                try? await Task.sleep(for: .milliseconds(700))
                _ = Snapshot.write(ContentView(model: model, voice: voice, phone: phone, scrollable: false),
                                   to: URL(filePath: dir).appending(path: String(format: "board-%02d.png", i)))
            }
        }
        exit(ok ? 0 : 1)
    }
    app.run()
} else {
    VeraApp.main()
}

struct VeraApp: App {
    @State private var model: BoardModel
    @State private var main: ChatModel
    @State private var voice: VoiceModel
    @State private var phone: PhoneModel

    init() {
        KeepAwake.start()
        let board = BoardModel(muted: muted)
        let main = ChatModel(board: board, pinnedStore: board.runtime.dataRoot.appending(path: "main-session.json"))
        _model = State(initialValue: board)
        _main = State(initialValue: main)
        let voiceModel = VoiceModel(chat: main)
        _voice = State(initialValue: voiceModel)
        let phoneModel = PhoneModel(board: board)
        _phone = State(initialValue: phoneModel)
        // `Vera --shot` from the terminal: the running board into a PNG.
        BoardShot.listen { url in Snapshot.write(ContentView(model: board, voice: voiceModel, phone: phoneModel, scrollable: false), to: url) }
    }

    var body: some Scene {
        WindowGroup("Vera v0.3", id: "board") {
            ContentView(model: model, voice: voice, phone: phone)
                .onAppear { model.start(); if !muted { phone.start(); voice.summary.start(); MacControl.askPermissions(); Task { await voice.startRecordingIfOn() } } }
                .preferredColorScheme(.dark)
                .environment(\.locale, Theme.locale)
        }
        .defaultSize(width: 1500, height: 980)

        Window("UI-кит Веры", id: "kit") {
            KitView().preferredColorScheme(.dark).environment(\.locale, Theme.locale)
        }
        .defaultSize(width: 960, height: 900)

    }
}

/// While Vera runs, the Mac does not fall asleep on idle: Hermes, its cron and the phone sensor live on this Mac.
/// The display may still go dark; closing the lid on battery still sleeps (macOS decides that, not apps).
enum KeepAwake {
    nonisolated(unsafe) private static var activity: NSObjectProtocol?
    static func start() {
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled],
                                                         reason: "Vera: Hermes, cron и телефон работают на этом Маке")
    }
}

@MainActor
enum Snapshot {
    static func write<V: View>(_ content: V, to url: URL) -> Bool {
        // ImageRenderer cannot draw Metal: the sphere draws its particles on a Canvas meanwhile (then back — in the
        // running app the live sphere stays on Metal).
        let was = ParticleSphere.offscreen
        ParticleSphere.offscreen = true
        defer { ParticleSphere.offscreen = was }
        let view = content.environment(\.colorScheme, .dark).environment(\.locale, Theme.locale)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        guard let image = renderer.cgImage else {
            FileHandle.standardError.write(Data("snapshot: nothing rendered\n".utf8))
            return false
        }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        do {
            try png.write(to: url)
            print(url.path)
            return true
        } catch {
            FileHandle.standardError.write(Data("snapshot: \(error)\n".utf8))
            return false
        }
    }
}
