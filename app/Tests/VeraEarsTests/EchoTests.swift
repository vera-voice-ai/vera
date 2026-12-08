import AVFoundation
import Testing
@testable import VeraEars

/// The echo canceller on synthetic sound, no devices: Vera's «music» goes to the reference, the microphone hears it
/// back delayed and quieter (a room), in 10 ms chunks on the host clock.
@Suite struct EchoTests {
    static let rate = 16_000

    /// A music-like signal: a few tones with a moving envelope plus a little noise — broadband, like a track.
    static func music(_ n: Int) -> [Float] {
        var g = SystemRandomNumberGenerator()
        return (0..<n).map { i in
            let t = Float(i) / Float(rate)
            let tones = sin(2 * .pi * 220 * t) + 0.6 * sin(2 * .pi * 330 * t) + 0.4 * sin(2 * .pi * 1250 * t + sin(3 * t))
            let env = 0.6 + 0.4 * sin(2 * .pi * 0.7 * t)
            return 0.15 * env * tones + 0.03 * Float.random(in: -1...1, using: &g)
        }
    }

    /// The room: 45 ms later, at half level, with a weaker reflection 30 ms after that.
    static func room(_ x: [Float]) -> [Float] {
        let d1 = rate * 45 / 1000, d2 = d1 + rate * 30 / 1000
        return x.indices.map { i in (i >= d1 ? 0.5 * x[i - d1] : 0) + (i >= d2 ? 0.2 * x[i - d2] : 0) }
    }

    static func energy(_ x: ArraySlice<Float>) -> Double { x.reduce(0) { $0 + Double($1 * $1) } / Double(max(1, x.count)) }

    /// Plays `played` into the reference and feeds `heard` to the canceller, chunk by chunk, from `startSeconds`.
    static func run(played: [Float]?, heard: [Float], reference: EchoReference) -> [Float] {
        let canceller = EchoCanceller(reference: reference)
        let chunk = 160 * 3
        let t0 = 1000.0
        var out: [Float] = []
        for start in stride(from: 0, to: heard.count, by: chunk) {
            let end = min(heard.count, start + chunk)
            let host = AVAudioTime.hostTime(forSeconds: t0 + Double(start) / Double(rate))
            if let played { reference.write(Array(played[start..<end]), hostTime: host) }
            out += canceller.process(Array(heard[start..<end]), hostTime: host)
        }
        return out
    }

    @Test func takesHerMusicOut() {
        let n = Self.rate * 8
        let played = Self.music(n), heard = Self.room(played)
        let reference = EchoReference()
        let out = Self.run(played: played, heard: heard, reference: reference)
        // After the filter has adapted (the last 3 s): the echo at least 20 dB down.
        let before = Self.energy(heard[(n - 3 * Self.rate)...]), after = Self.energy(out[(out.count - 3 * Self.rate)...])
        let db = 10 * log10(before / max(after, 1e-12))
        #expect(db > 20, "подавлено на \(db) дБ")
    }

    /// The player's clock runs late against the microphone's (the music is stamped 60 ms after it really sounded):
    /// the echo seems to come before the music — still found and taken out.
    @Test func takesItOutWhenTheClocksDisagree() {
        let n = Self.rate * 8, skew = Self.rate * 60 / 1000
        let played = Self.music(n + skew)
        // The microphone hears what sounded 45 ms before; the reference written 60 ms "later" than it was.
        let heard = Self.room(Array(played[skew...]))
        let late = Array(played[0..<n])
        let reference = EchoReference()
        let out = Self.run(played: late, heard: heard, reference: reference)
        let before = Self.energy(heard[(n - 3 * Self.rate)...]), after = Self.energy(out[(out.count - 3 * Self.rate)...])
        let db = 10 * log10(before / max(after, 1e-12))
        #expect(db > 20, "подавлено на \(db) дБ")
    }

    /// The owner talks over her music: his voice stays (within 6 dB of itself) while the music under it goes.
    @Test func keepsTheVoiceOverTheMusic() {
        let n = Self.rate * 10
        let played = Self.music(n)
        // A voice in the last 3 s: a 520 Hz buzz with syllable-like bursts — nothing like the music's tones.
        let voice: [Float] = (0..<n).map { i in
            guard i >= n - 3 * Self.rate else { return 0 }
            let t = Float(i) / Float(Self.rate)
            return 0.12 * sin(2 * .pi * 520 * t) * (sin(2 * .pi * 3 * t) > 0 ? 1 : 0.1)
        }
        let room = Self.room(played)
        let heard = zip(room, voice).map(+)
        let out = Self.run(played: played, heard: heard, reference: EchoReference())
        // The output lags the input a little: compare the last 2.5 s of each.
        let v = Self.energy(voice[(n - Self.rate * 5 / 2)...]), o = Self.energy(out[(out.count - Self.rate * 5 / 2)...])
        let db = 10 * log10(o / v)
        #expect(db > -6 && db < 3, "голос: \(db) дБ от себя")
    }

    /// The player's buffers come stamped with jitter (±4 ms) and a few samples short or long each (the rate
    /// conversion): they are laid end to end, and the echo still goes.
    @Test func jitteryPlayerBuffers() {
        let n = Self.rate * 8
        let played = Self.music(n), heard = Self.room(played)
        let reference = EchoReference(), canceller = EchoCanceller(reference: reference)
        var g = SystemRandomNumberGenerator()
        // The player: buffers of ~100 ms, 1600 ± 6 samples, stamped ± 4 ms off.
        var at = 0
        while at < n {
            let len = min(n - at, 1600 + Int.random(in: -6...6, using: &g))
            let off = Double(Int.random(in: -64...64, using: &g)) / Double(Self.rate)
            reference.write(Array(played[at..<at + len]), hostTime: AVAudioTime.hostTime(forSeconds: 1000 + Double(at) / Double(Self.rate) + off))
            at += len
        }
        var out: [Float] = []
        for start in stride(from: 0, to: n, by: 480) {
            let end = min(n, start + 480)
            out += canceller.process(Array(heard[start..<end]), hostTime: AVAudioTime.hostTime(forSeconds: 1000 + Double(start) / Double(Self.rate)))
        }
        let before = Self.energy(heard[(n - 3 * Self.rate)...]), after = Self.energy(out[(out.count - 3 * Self.rate)...])
        let db = 10 * log10(before / max(after, 1e-12))
        #expect(db > 20, "подавлено на \(db) дБ")
    }

    @Test func voiceWithoutMusicPassesUntouched() {
        let n = Self.rate * 2
        let voice = Self.music(n)   // any sound; nothing of hers is playing
        let out = Self.run(played: nil, heard: voice, reference: EchoReference())
        #expect(out == voice)
    }
}
