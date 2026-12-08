import Accelerate
import Foundation
import SileroVoice

/// Judges whether a phrase is finished, from its sound. The ears ask it when the VAD hears silence.
public protocol TurnJudge: AnyObject {
    /// Probability (0…1) that the speaker has finished, or nil when it cannot tell (the phrase still ends then).
    func completion(_ phrase: [Float]) -> Double?
}

/// An async judge: answers later, on any thread. The listener keeps gathering
/// audio while waiting (the `holding` window is the timeout); a late answer is ignored.
public protocol AsyncTurnJudge: AnyObject {
    func judge(_ phrase: [Float], _ reply: @escaping @Sendable (Double?) -> Void)
}

/// Smart Turn v3.2 (Pipecat) in the box: the last 8 s of the phrase as Whisper log-mel features (`SmartTurnFeatures`),
/// the model on the box's onnxruntime (the ears' library) — no process, no Python. Mechanics, not meaning: it hears
/// intonation and pauses, not words.
public final class SmartTurn: TurnJudge, AsyncTurnJudge, @unchecked Sendable {
    public static let fileName = "smart-turn-v3.2-cpu.onnx"
    private let modelURL: URL, library: URL
    private var model: OnnxModel?
    /// Every model run is here, never on the ears' queue.
    private let queue = DispatchQueue(label: "vera.smart-turn", qos: .userInitiated)

    /// nil when the ears have no Smart Turn model (an older build).
    public init?(ears: EarsRuntime) {
        modelURL = ears.smartTurnModel; library = ears.onnxruntime
        guard FileManager.default.fileExists(atPath: modelURL.path), FileManager.default.fileExists(atPath: library.path) else { return nil }
    }

    private func loaded() throws -> OnnxModel {
        if let model { return model }
        try OnnxRuntime.load(dylib: library)
        let m = try OnnxModel(url: modelURL, threads: 2)
        model = m
        return m
    }

    /// Loads the model ahead (at the start of listening).
    public func warm() { queue.async { [weak self] in _ = try? self?.loaded() } }

    /// Async: the run is on the judge's own queue; the reply lands there and the listener routes it back to its queue
    /// (a stale generation is ignored there).
    public func judge(_ phrase: [Float], _ reply: @escaping @Sendable (Double?) -> Void) {
        queue.async { [weak self] in reply(self?.probability(phrase)) }
    }

    public func completion(_ phrase: [Float]) -> Double? { queue.sync { probability(phrase) } }

    private func probability(_ phrase: [Float]) -> Double? {
        guard let m = try? loaded() else { return nil }
        let features = SmartTurnFeatures.logMel(SmartTurnFeatures.fit(phrase))
        let out = try? m.run([.float("input_features", features, [1, Int64(SmartTurnFeatures.mels), Int64(SmartTurnFeatures.frames)])],
                             outputs: ["logits"])
        return out?.first?.data.first.map(Double.init)
    }
}

/// Whisper's log-mel features as Smart Turn was trained on (WhisperFeatureExtractor, chunk_length 8): the audio
/// normalised, 400-sample Hann frames every 160 samples (reflect padding, centred), power spectrum, 80 Slaney mel
/// filters up to 8 kHz, log10, floor 8 below the peak, (x + 4) / 4. In doubles, as numpy did in the Python worker
/// this replaces; checked against it in `SmartTurnTests`.
public enum SmartTurnFeatures {
    public static let rate = 16_000, nFFT = 400, hop = 160, mels = 80, seconds = EarsTuning.turnWindow
    public static let samples = rate * seconds
    public static let frames = samples / hop          // 800: the last frame of 801 is dropped, as Whisper does
    static let bins = nFFT / 2 + 1

    /// The last 8 s, or zeros in front of a shorter phrase.
    public static func fit(_ audio: [Float]) -> [Float] {
        audio.count >= samples ? Array(audio.suffix(samples)) : [Float](repeating: 0, count: samples - audio.count) + audio
    }

    /// Mel filters [bins × mels], row-major: librosa.filters.mel(sr=16000, n_fft=400, n_mels=80) — Slaney scale and norm.
    public static let filters: [Double] = {
        func hzToMel(_ f: Double) -> Double {
            let fSp = 200.0 / 3, minLogHz = 1000.0, minLogMel = minLogHz / fSp, step = log(6.4) / 27
            return f < minLogHz ? f / fSp : minLogMel + log(f / minLogHz) / step
        }
        func melToHz(_ m: Double) -> Double {
            let fSp = 200.0 / 3, minLogHz = 1000.0, minLogMel = minLogHz / fSp, step = log(6.4) / 27
            return m < minLogMel ? m * fSp : minLogHz * exp(step * (m - minLogMel))
        }
        let fft = (0..<bins).map { Double($0) * Double(rate) / Double(nFFT) }
        let lo = hzToMel(0), hi = hzToMel(Double(rate) / 2)
        let melF = (0..<(mels + 2)).map { melToHz(lo + (hi - lo) * Double($0) / Double(mels + 1)) }
        var w = [Double](repeating: 0, count: bins * mels)
        for m in 0..<mels {
            let enorm = 2 / (melF[m + 2] - melF[m])
            for b in 0..<bins {
                let lower = (fft[b] - melF[m]) / (melF[m + 1] - melF[m])
                let upper = (melF[m + 2] - fft[b]) / (melF[m + 2] - melF[m + 1])
                w[b * mels + m] = max(0, min(lower, upper)) * enorm
            }
        }
        return w
    }()

    /// The DFT as two matrices [nFFT × bins] with the periodic Hann window folded in (400 is no power of two).
    private static let basis: (cos: [Double], sin: [Double]) = {
        var c = [Double](repeating: 0, count: nFFT * bins), s = c
        for n in 0..<nFFT {
            let win = 0.5 - 0.5 * cos(2 * .pi * Double(n) / Double(nFFT))
            for k in 0..<bins {
                let a = 2 * .pi * Double(k * n) / Double(nFFT)
                c[n * bins + k] = cos(a) * win; s[n * bins + k] = sin(a) * win
            }
        }
        return (c, s)
    }()

    /// [mels × frames] row-major, as the model's `input_features` [1, 80, 800].
    public static func logMel(_ audio: [Float]) -> [Float] {
        let n = audio.count
        var x = audio.map(Double.init)
        let mean = x.reduce(0, +) / Double(n)
        let variance = x.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(n)
        let scale = 1 / (variance + 1e-7).squareRoot()
        for i in x.indices { x[i] = (x[i] - mean) * scale }
        // Reflect padding by nFFT/2 on both sides (numpy's "reflect": the edge sample is not repeated).
        let pad = nFFT / 2
        var padded = [Double](repeating: 0, count: n + 2 * pad)
        for i in 0..<pad { padded[pad - 1 - i] = x[i + 1]; padded[pad + n + i] = x[n - 2 - i] }
        for i in 0..<n { padded[pad + i] = x[i] }
        let count = 1 + (padded.count - nFFT) / hop
        var framesM = [Double](repeating: 0, count: count * nFFT)
        for f in 0..<count { for i in 0..<nFFT { framesM[f * nFFT + i] = padded[f * hop + i] } }
        // Real and imaginary parts: [count × nFFT] · [nFFT × bins].
        var re = [Double](repeating: 0, count: count * bins), im = re
        vDSP_mmulD(framesM, 1, basis.cos, 1, &re, 1, vDSP_Length(count), vDSP_Length(bins), vDSP_Length(nFFT))
        vDSP_mmulD(framesM, 1, basis.sin, 1, &im, 1, vDSP_Length(count), vDSP_Length(bins), vDSP_Length(nFFT))
        var power = [Double](repeating: 0, count: count * bins)
        for i in power.indices { power[i] = re[i] * re[i] + im[i] * im[i] }
        var mel = [Double](repeating: 0, count: count * mels)                    // [count × mels]
        vDSP_mmulD(power, 1, filters, 1, &mel, 1, vDSP_Length(count), vDSP_Length(mels), vDSP_Length(bins))
        let used = min(count - 1, frames)
        var out = [Double](repeating: 0, count: mels * frames)
        var peak = -Double.infinity
        for m in 0..<mels {
            for f in 0..<used {
                let v = log10(max(1e-10, mel[f * mels + m]))
                out[m * frames + f] = v; peak = max(peak, v)
            }
        }
        return out.map { Float((max($0, peak - 8) + 4) / 4) }
    }
}
