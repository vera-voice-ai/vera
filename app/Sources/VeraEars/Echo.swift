import AVFoundation
import CSpeex
import Foundation

/// What Vera herself plays on this Mac — her music and her voice — on the same clock as the microphone: 16 kHz mono
/// samples placed by the host time they were rendered at, one track per player (each plays from its own engine), summed
/// when read. The microphone takes it out of what it hears (`EchoCanceller`), so Vera does not hear her own music as
/// speech, nor herself — and can be interrupted by voice. Rings of the last few seconds; written from the players' audio
/// threads, read from the microphone's.
public final class EchoReference: @unchecked Sendable {
    public static let shared = EchoReference()
    public enum Source: Sendable { case music, voice }

    static let rate = 16_000.0
    private let music = EchoTrack(), voice = EchoTrack()
    private func track(_ s: Source) -> EchoTrack { s == .music ? music : voice }

    /// Samples rendered at `hostTime` (the first of them), 16 kHz mono.
    public func write(_ samples: [Float], hostTime: UInt64, source: Source = .music) {
        track(source).write(samples, hostTime: hostTime)
    }

    /// A buffer of a player's output as it is rendered (a tap on its mixer): mixed down to mono, brought to 16 kHz.
    public func write(_ buffer: AVAudioPCMBuffer, at when: AVAudioTime, source: Source = .music) {
        guard let samples = track(source).convert(buffer, at: when) else { return }
        if source == .music { SpectrumTrace.played.feed(samples) }
        track(source).write(samples, hostTime: when.hostTime)
    }

    /// How far the reference is there: the earliest end among the players sounding now (the canceller waits for all of
    /// them), or the latest end when none is.
    var end: Int? {
        let ends = [music, voice].compactMap { t in t.recent ? t.end : nil }
        return ends.min() ?? [music.end, voice.end].compactMap { $0 }.max()
    }

    /// `count` samples from absolute index `from`: both players summed; silence where nothing was written.
    func read(from: Int, count: Int) -> [Float] {
        let a = music.read(from: from, count: count), b = voice.read(from: from, count: count)
        return zip(a, b).map(+)
    }

    /// Vera played something audible within the last `seconds` (by the host clock).
    func playing(within seconds: Double, now: UInt64) -> Bool {
        music.playing(within: seconds, now: now) || voice.playing(within: seconds, now: now)
    }

    static func index(_ hostTime: UInt64) -> Int { Int((AVAudioTime.seconds(forHostTime: hostTime) * rate).rounded()) }
}

/// One player's output on the host clock: a ring of the last 4 s.
final class EchoTrack: @unchecked Sendable {
    private static let size = 16_000 * 4
    private var ring = [Float](repeating: 0, count: size)
    /// The absolute sample index (host seconds × 16 000) one past the last sample written; nil before anything.
    private var endIndex: Int?
    /// When something audible was last written (host seconds).
    private var loudAt: Double = -.infinity
    private var converter: AVAudioConverter?
    private let lock = NSLock()

    func write(_ samples: [Float], hostTime: UInt64) {
        guard !samples.isEmpty else { return }
        var start = EchoReference.index(hostTime)
        var peak: Float = 0
        for s in samples { peak = max(peak, abs(s)) }
        lock.lock(); defer { lock.unlock() }
        // Buffers follow each other: each goes right after the last one. Their own stamps jitter by milliseconds and
        // the rate conversion hands out a few samples more or less each time — placed by the stamp, the music would
        // have a click every buffer and the filter could not follow it. The stamp only re-anchors after a real gap
        // or a drift of more than 0.15 s.
        if let e = endIndex, abs(start - e) < Int(EchoReference.rate * 0.15) { start = e }
        // A gap since the last write (a pause, a new track after a stop): silence there, not what was there 4 s ago.
        if let e = endIndex, start > e { for k in e..<min(start, e + Self.size) { ring[k % Self.size] = 0 } }
        for (i, s) in samples.enumerated() { ring[(start + i) % Self.size] = s }
        endIndex = max(endIndex ?? 0, start + samples.count)
        if peak > 0.001 { loudAt = AVAudioTime.seconds(forHostTime: hostTime) }
    }

    /// The buffer mixed down to mono and brought to 16 kHz (the converter kept per rate, so it streams).
    func convert(_ buffer: AVAudioPCMBuffer, at when: AVAudioTime) -> [Float]? {
        guard let ch = buffer.floatChannelData, buffer.frameLength > 0, when.isHostTimeValid else { return nil }
        let n = Int(buffer.frameLength), channels = Int(buffer.format.channelCount)
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: 1,
                                       interleaved: false),
              let one = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength), let dst = one.floatChannelData else { return nil }
        one.frameLength = buffer.frameLength
        for i in 0..<n {
            var sum: Float = 0
            for c in 0..<channels { sum += ch[c][i] }
            dst[0][i] = sum / Float(channels)
        }
        if converter?.inputFormat.sampleRate != mono.sampleRate { converter = AVAudioConverter(from: mono, to: AudioInput.format) }
        guard let converter else { return nil }
        return try? AudioInput.convert(one, with: converter)
    }

    var end: Int? { lock.lock(); defer { lock.unlock() }; return endIndex }
    /// Audible within the last 3 s by the wall of written samples — it is sounding now.
    var recent: Bool { playing(within: 3, now: mach_absolute_time()) }

    func read(from: Int, count: Int) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        guard let e = endIndex else { return [Float](repeating: 0, count: count) }
        return (0..<count).map { i in
            let k = from + i
            return k < e && k >= e - Self.size ? ring[k % Self.size] : 0
        }
    }

    func playing(within seconds: Double, now: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return AVAudioTime.seconds(forHostTime: now) - loudAt < seconds
    }
}

/// Takes Vera's own music out of the microphone: SpeexDSP's adaptive echo canceller (MDF) fed with what she played
/// (`EchoReference`) at the same moments, and its preprocessor suppressing the echo the filter leaves. 10 ms frames.
/// The two clocks (the player's render time, the microphone's capture time) are not exact, and the way through the
/// speakers and the room adds its own delay: the filter sees the music `lead` ahead of the microphone and is `tail`
/// long, so a delay from −0.12 s to +0.48 s is found. To have the music that far ahead, the microphone waits for it
/// (at most `wait` — then goes on with silence as the reference): Vera hears 0.1–0.2 s later while her music plays.
/// While nothing of hers has sounded for 3 s the microphone passes through untouched.
public final class EchoCanceller: @unchecked Sendable {
    static let frame = 160
    static let tail = 9600
    static let lead = 1920
    static let wait = 6400
    private let reference: EchoReference
    private let echo: OpaquePointer
    private let pre: OpaquePointer
    /// Microphone samples not yet processed, and the absolute index of the first of them.
    private var pending: [Float] = []
    private var pendingAt: Int?
    private var window = (heard: 0.0, left: 0.0, frames: 0)

    /// What the canceller does now, for the board: working (her music plays), how loud the music came into the
    /// microphone and how much was left (dB, over the last second), the delay the filter found (ms).
    public struct Live: Sendable { public var active = false; public var heardDB = -120.0; public var leftDB = -120.0; public var delayMs: Int?; public var at = Date.distantPast }
    nonisolated(unsafe) public static var live = Live()
    /// The filter has settled on what plays now: over half a second with her sound loud in the microphone, at least
    /// `settledDB` of it was taken out. Until then what is left of her voice is as loud as a person talking over her
    /// (measured 2026-12-03: −35…−41 dB left for ~3 s after a fresh start, ~0.7 s when she speaks again after a pause;
    /// −55…−62 dB after), so the barge-in waits for it. False again when nothing of hers plays.
    nonisolated(unsafe) public static var settled = false
    static let settledDB = 12.0
    private var settle = (heard: 0.0, left: 0.0, frames: 0)
    /// Where to append the live numbers every 10 s while her music plays (`echo.jsonl` in the ears' journal folder);
    /// nil — nowhere. Levels and the delay only, nothing of the sound.
    nonisolated(unsafe) public static var journal: URL?
    private var published = 0

    public init(reference: EchoReference = .shared) {
        self.reference = reference
        echo = speex_echo_state_init(Int32(Self.frame), Int32(Self.tail))
        pre = speex_preprocess_state_init(Int32(Self.frame), Int32(EchoReference.rate))
        var rate = Int32(EchoReference.rate)
        speex_echo_ctl(echo, SPEEX_ECHO_SET_SAMPLING_RATE, &rate)
        speex_preprocess_ctl(pre, SPEEX_PREPROCESS_SET_ECHO_STATE, UnsafeMutableRawPointer(echo))
        // The echo the filter leaves is suppressed by the preprocessor's gain — which it applies only with its denoiser
        // on (preprocess.c: «if noise suppression is off, don't apply the gain»). So the denoiser is on but mild (−6 dB:
        // the voice as it was), the echo pushed down hard (−50 dB, −30 dB while someone speaks over it); no gain
        // control, no dereverb.
        var on: Int32 = 1, off: Int32 = 0, noise: Int32 = -6, echoDown: Int32 = -50, echoTalk: Int32 = -30
        speex_preprocess_ctl(pre, SPEEX_PREPROCESS_SET_DENOISE, &on)
        speex_preprocess_ctl(pre, SPEEX_PREPROCESS_SET_NOISE_SUPPRESS, &noise)
        speex_preprocess_ctl(pre, SPEEX_PREPROCESS_SET_ECHO_SUPPRESS, &echoDown)
        speex_preprocess_ctl(pre, SPEEX_PREPROCESS_SET_ECHO_SUPPRESS_ACTIVE, &echoTalk)
        speex_preprocess_ctl(pre, SPEEX_PREPROCESS_SET_AGC, &off)
        speex_preprocess_ctl(pre, SPEEX_PREPROCESS_SET_DEREVERB, &off)
    }

    deinit {
        speex_preprocess_state_destroy(pre)
        speex_echo_state_destroy(echo)
    }

    /// The microphone's 16 kHz chunk whose first sample was captured at `hostTime`, with Vera's music taken out —
    /// what is ready of it: while her music plays the output lags by `lead` and a little (see above).
    public func process(_ samples: [Float], hostTime: UInt64) -> [Float] {
        let start = EchoReference.index(hostTime)
        guard reference.playing(within: 3, now: hostTime) else {
            // Nothing of hers sounding: the microphone as it is (and what was waiting goes out first).
            let out = pending + samples
            pending = []; pendingAt = nil
            if Self.live.active { Self.live.active = false; Self.live.at = Date() }
            Self.settled = false; settle = (0, 0, 0)
            return out
        }
        // Continue the frame clock while chunks follow each other; start it again after a gap or a jump.
        if pendingAt == nil || abs((pendingAt! + pending.count) - start) > Self.frame * 8 {
            let out = pending
            pending = []; pendingAt = start
            if !out.isEmpty { return out + process(samples, hostTime: hostTime) }
        }
        pending += samples
        var out: [Float] = []
        var near = [Int16](repeating: 0, count: Self.frame), far = [Int16](repeating: 0, count: Self.frame)
        var clean = [Int16](repeating: 0, count: Self.frame)
        let written = reference.end ?? 0
        while pending.count >= Self.frame {
            let at = pendingAt!
            // The music `lead` ahead must be there — or the microphone has waited long enough.
            guard written >= at + Self.lead + Self.frame || pending.count >= Self.wait else { break }
            let ref = reference.read(from: at + Self.lead, count: Self.frame)
            for i in 0..<Self.frame { near[i] = Self.pcm(pending[i]); far[i] = Self.pcm(ref[i]) }
            speex_echo_cancellation(echo, near, far, &clean)
            speex_preprocess_run(pre, &clean)
            var h = 0.0, l = 0.0
            for i in 0..<Self.frame { let x = Float(clean[i]) / 32_768; out.append(x); l += Double(x * x); h += Double(pending[i] * pending[i]) }
            Self.stats.heard += h; Self.stats.left += l; Self.stats.frames += 1
            window.heard += h; window.left += l; window.frames += 1
            settle.heard += h; settle.left += l; settle.frames += 1
            if settle.frames >= 50 {
                let n = Double(settle.frames * Self.frame)
                let heard = 10 * log10(settle.heard / n + 1e-12), left = 10 * log10(settle.left / n + 1e-12)
                // Her sound loud enough to judge by (over the room's −48 dB), and taken down far enough.
                if heard > -42, heard - left >= Self.settledDB { Self.settled = true }
                settle = (0, 0, 0)
            }
            if window.frames >= 100 { publish() }
            pending.removeFirst(Self.frame)
            pendingAt = at + Self.frame
        }
        return out
    }

    /// The last second, for the board: levels, and the delay where the filter's impulse response is strongest.
    private func publish() {
        let n = Double(window.frames * Self.frame)
        var response = [Int32](repeating: 0, count: Self.tail)
        speex_echo_ctl(echo, SPEEX_ECHO_GET_IMPULSE_RESPONSE, &response)
        var best = 0, peak: Int32 = 0
        for (i, v) in response.enumerated() where abs(v) > peak { peak = abs(v); best = i }
        Self.live = Live(active: true, heardDB: 10 * log10(window.heard / n + 1e-12), leftDB: 10 * log10(window.left / n + 1e-12),
                         delayMs: peak > 0 ? (best - Self.lead) * 1000 / Int(EchoReference.rate) : nil, at: Date())
        window = (0, 0, 0)
        published += 1
        if published % 10 == 0, let url = Self.journal {
            let l = Self.live
            let line = String(format: "{\"t\": %.0f, \"heard_db\": %.1f, \"left_db\": %.1f, \"delay_ms\": %@}\n",
                              Date().timeIntervalSince1970, l.heardDB, l.leftDB, l.delayMs.map(String.init) ?? "null")
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
            else { try? Data(line.utf8).write(to: url) }
        }
    }

    /// Since the start (for `Vera --mic-check --music`): energy heard and left while her music played, frames counted.
    nonisolated(unsafe) public static var stats = (heard: 0.0, left: 0.0, frames: 0)

    static func pcm(_ x: Float) -> Int16 { Int16(max(-32_768, min(32_767, (x * 32_768).rounded()))) }
}
