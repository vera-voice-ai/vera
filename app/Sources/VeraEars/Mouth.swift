import AVFoundation
import CVeraCatch
import Foundation
import SileroVoice

/// Where Vera's voice lies: Silero as ONNX with its Swift text side (SileroVoice, as the phone speaks) — `VERA_VOICE` →
/// the app's `Resources/voice` → the build output `~/.vera03/build/mouth-ios/out` (scripts/build-mouth-ios.sh), run
/// on the box's onnxruntime (the ears' library). No Python in the box: the Python of scripts/build-mouth.sh only
/// exports the networks.
public struct MouthRuntime: Sendable, Equatable {
    public let root: URL
    public let onnxruntime: URL
    public init(root: URL, onnxruntime: URL) { self.root = root; self.onnxruntime = onnxruntime }

    public var stamp: URL { root.appending(path: "mouth-ios.stamp.json") }
    public var speaker: String { info["speaker"] as? String ?? "baya" }
    public var modelName: String { info["model"] as? String ?? "silero" }

    private var info: [String: Any] {
        guard let data = try? Data(contentsOf: stamp),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    public static func voiceDir(environment: [String: String] = ProcessInfo.processInfo.environment,
                                bundle: Bundle = .main) -> URL? {
        var candidates: [URL] = []
        if let path = environment["VERA_VOICE"], !path.isEmpty { candidates.append(URL(fileURLWithPath: path)) }
        if let res = bundle.resourceURL { candidates.append(res.appending(path: "voice")) }
        candidates.append(FileManager.default.homeDirectoryForCurrentUser.appending(path: ".vera03/build/mouth-ios/out"))
        return candidates.first(where: SileroVoice.isComplete)
    }

    /// nil without the voice or without the ears' onnxruntime: Vera then speaks with the system voice.
    public static func resolve(environment: [String: String] = ProcessInfo.processInfo.environment,
                               bundle: Bundle = .main) -> MouthRuntime? {
        guard let dir = voiceDir(environment: environment, bundle: bundle),
              let ears = EarsRuntime.resolve(environment: environment, bundle: bundle),
              FileManager.default.fileExists(atPath: ears.onnxruntime.path) else { return nil }
        return MouthRuntime(root: dir, onnxruntime: ears.onnxruntime)
    }
}

/// Silero in Swift (SileroVoice) on the box's onnxruntime: no process, loads in about a second, a sentence in tens of
/// milliseconds. The same networks and text side as the phone, the same voice as the Python worker.
final class SwiftVoice: @unchecked Sendable {
    private let dir: URL
    private let library: URL
    private let speaker: String
    private var voice: SileroVoice?
    private let lock = NSLock()

    init(dir: URL, onnxruntime: URL, speaker: String) { self.dir = dir; library = onnxruntime; self.speaker = speaker }

    private func loaded() throws -> SileroVoice {
        if let voice { return voice }
        try OnnxRuntime.load(dylib: library)
        let v = try SileroVoice(dir: dir, threads: 4)
        voice = v
        return v
    }

    func warm() throws { lock.lock(); defer { lock.unlock() }; _ = try loaded() }

    func synthesize(_ text: String) throws -> (pcm: [Float], rate: Double, ms: Int) {
        lock.lock(); defer { lock.unlock() }
        let t0 = Date()
        let pcm = try loaded().synthesize(text, speaker: speaker)
        return (pcm, Double(SileroVoice.sampleRate), Int(Date().timeIntervalSince(t0) * 1000))
    }
}

/// Vera's mouth: sentences in, Silero speaks them in order at `speed` (pitch kept). The next sentence is synthesised
/// while the current one plays. `onSentence` fires when a sentence starts sounding (the text is shown with it).
public final class Mouth: @unchecked Sendable {
    public let runtime: MouthRuntime
    private let worker: SwiftVoice
    /// Replaced whole when macOS stops it (the audio hardware changed: sleep, AirPods, a display) — see `fresh()`.
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private var pitch = AVAudioUnitTimePitch()
    /// Synthesis runs here, one sentence at a time.
    private let synthQueue = DispatchQueue(label: "vera.mouth.synth")
    /// Playback state; guarded by `lock` (callbacks come from the audio thread, `stop` from the main one).
    private let lock = NSLock()
    private var generation = 0
    private var pending = 0
    private var revealQueue: [Sentence] = []
    private let format: AVAudioFormat

    /// A sentence starts sounding: its text and the tag it was given.
    public var onSentence: (@Sendable (Sentence) -> Void)?
    /// A sentence as it starts sounding: its text, tag, outline (peaks per 20 ms of audio) and length at `speed`.
    public struct Sentence: Sendable {
        public let text: String
        public let tag: Int
        public let peaks: [Float]
        public let seconds: Double
    }
    public var onIdle: (@Sendable () -> Void)?
    public var onError: (@Sendable (String) -> Void)?

    public var speed: Float = 1.05 { didSet { pitch.rate = speed } }

    public init(runtime: MouthRuntime) {
        self.runtime = runtime
        worker = SwiftVoice(dir: runtime.root, onnxruntime: runtime.onnxruntime, speaker: runtime.speaker)
        format = AVAudioFormat(standardFormatWithSampleRate: Double(SileroVoice.sampleRate), channels: 1)!
        wire()
    }

    private func wire() {
        engine.attach(player)
        engine.attach(pitch)
        engine.connect(player, to: pitch, format: format)
        engine.connect(pitch, to: engine.mainMixerNode, format: format)
        pitch.rate = speed
        // What she says, as it is rendered — for the microphone to take her own voice out of what it hears (and so
        // to stay open while she speaks: she is interrupted by voice). On every fresh engine: the tap goes with it.
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, when in
            EchoReference.shared.write(buffer, at: when, source: .voice)
        }
    }

    /// macOS stops the engine by itself, silently, when the audio hardware changes, and the old engine's player then
    /// aborts the app on `play` (2026-12-01, as the microphone's did on 11-30). A fresh engine reads the devices as they
    /// are now. Sentences queued on the old one are dropped — they would never sound. Called with `lock` held.
    private func fresh() {
        engine = AVAudioEngine(); player = AVAudioPlayerNode(); pitch = AVAudioUnitTimePitch()
        wire()
        pending = 1                    // the sentence being played now
        revealQueue.removeAll()
    }

    /// Loads the model in the background so the first answer is not late.
    public func warm() { synthQueue.async { [worker] in try? worker.warm() } }

    /// `text` is what the screen shows; `voice` (if given) is what Silero reads — numbers, signs and Latin as words.
    public func say(_ text: String, voice: String? = nil, tag: Int = 0) {
        lock.lock(); let gen = generation; pending += 1; lock.unlock()
        synthQueue.async { [self] in
            do {
                let spoken = (voice ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !spoken.isEmpty else { lock.lock(); finishLocked(played: false); lock.unlock(); return }
                let out = try worker.synthesize(spoken)
                lock.lock(); defer { lock.unlock() }
                guard gen == generation else { return }
                guard !out.pcm.isEmpty, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(out.pcm.count)) else {
                    finishLocked(played: false); return
                }
                buf.frameLength = AVAudioFrameCount(out.pcm.count)
                out.pcm.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: out.pcm.count) }
                if !engine.isRunning { fresh(); try engine.start() }
                let node = player
                node.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                    guard let self else { return }
                    self.lock.lock(); defer { self.lock.unlock() }
                    if gen == self.generation, node === self.player { self.finishLocked(played: true) }
                }
                // The text appears when its sound starts: now if nothing plays, else when the one before ends.
                let per = max(1, Int(format.sampleRate / 50))
                let peaks = stride(from: 0, to: out.pcm.count, by: per).map { i in
                    out.pcm[i..<min(i + per, out.pcm.count)].reduce(Float(0)) { max($0, abs($1)) }
                }
                let sentence = Sentence(text: text, tag: tag, peaks: peaks,
                                        seconds: Double(out.pcm.count) / format.sampleRate / Double(max(0.1, speed)))
                revealQueue.append(sentence)
                if revealQueue.count == 1 { onSentence?(sentence) }
                if !player.isPlaying, let reason = vera_catch({ node.play() }) {
                    engine.stop(); revealQueue.removeAll()      // the next sentence starts on a fresh engine
                    throw NSError(domain: "Vera", code: 4, userInfo: [NSLocalizedDescriptionKey: "звук не включился: \(reason)"])
                }
            } catch {
                lock.lock(); defer { lock.unlock() }
                guard gen == generation else { return }
                onError?(error.localizedDescription)
                finishLocked(played: false)
            }
        }
    }

    private func finishLocked(played: Bool) {
        pending = max(0, pending - 1)
        if played, !revealQueue.isEmpty {
            revealQueue.removeFirst()
            if let next = revealQueue.first { onSentence?(next) }
        }
        if pending == 0 { onIdle?() }
    }

    /// Silence now: the queue is dropped and the sound stops at once.
    public func stop() {
        lock.lock()
        generation += 1
        pending = 0
        revealQueue.removeAll()
        let node = player
        lock.unlock()
        node.stop()
        onIdle?()
    }
}
