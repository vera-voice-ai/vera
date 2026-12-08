import CSherpa
import Foundation

/// The speech engine Vera listens with, in the box: GigaAM v4 (RNN-T with punctuation, Russian and English).
/// One engine since 2026-11-30 — T-one is gone; the journal keeps the engine's name per phrase.
public enum EarsEngine: String, CaseIterable, Sendable, Codable {
    /// Streaming (GigaAMStreamRecognizer, the official export on onnxruntime) when the box has it; otherwise the
    /// offline sherpa-onnx build re-reads the phrase every half second.
    case gigaam = "gigaam-v4"

    public var title: String { "GigaAM v4" }
}

/// One phrase at a time: `begin`, `feed` audio (16 kHz mono float) and get the text so far, `end` for the final text.
public protocol PhraseRecognizer: AnyObject {
    func begin()
    /// The text so far, when there is something new to show.
    func feed(_ samples: [Float]) -> String?
    func end() -> String
}

private func take(_ p: UnsafeMutablePointer<CChar>?) -> String {
    guard let p else { return "" }
    defer { vera_sherpa_free(p) }
    return String(cString: p).trimmingCharacters(in: .whitespacesAndNewlines)
}

/// GigaAM over a growing window: the whole phrase is decoded again every `interval` seconds of new audio.
public final class GigaAMRecognizer: PhraseRecognizer {
    let handle: UnsafeMutableRawPointer   // TimedTranscriber decodes with token times through it
    private var audio: [Float] = []
    private var sinceDecode = 0
    private let interval: Int

    public init(runtime: EarsRuntime, interval: Double = 0.5, threads: Int32 = 2) throws {
        try SherpaLibrary.load(runtime)
        // GigaAM takes 64 mel bins; v4 is a transducer (encoder, decoder, joiner).
        guard let h = vera_offline_create_nemo_transducer(runtime.gigaAMEncoder.path, runtime.gigaAMDecoder.path,
                                                          runtime.gigaAMJoiner.path, runtime.gigaAMTokens.path, 64, threads) else {
            throw EarsError.model("GigaAM")
        }
        handle = h
        self.interval = Int(interval * 16_000)
    }
    deinit { vera_offline_destroy(handle) }

    public func begin() { audio.removeAll(keepingCapacity: true); sinceDecode = 0 }

    public func feed(_ samples: [Float]) -> String? {
        audio += samples
        sinceDecode += samples.count
        guard sinceDecode >= interval else { return nil }
        sinceDecode = 0
        return decode()
    }

    public func end() -> String { decode() }

    public func decode(_ samples: [Float]? = nil) -> String {
        let s = samples ?? audio
        return s.withUnsafeBufferPointer { take(vera_offline_decode(handle, $0.baseAddress, Int32($0.count), 16_000)) }
    }
}

public enum Recognizers {
    public static func make(_ engine: EarsEngine, runtime: EarsRuntime) throws -> PhraseRecognizer {
        switch engine {
        case .gigaam:
            // The streaming export when it is in the box: the text grows chunk by chunk (the lock's future context,
            // 640 ms), nothing re-read; without it, the offline model re-reads the phrase every half second.
            if let dir = runtime.streamDir { return try GigaAMStreamRecognizer(dir: dir, onnxruntime: runtime.onnxruntime) }
            return try GigaAMRecognizer(runtime: runtime)
        }
    }
}
