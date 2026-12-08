import Foundation
import Testing
@testable import VeraEars

/// Smart Turn's features against the Python worker they replace (numpy, smart-turn-mel-filters.npy — Whisper's own
/// filters), on 1 s of two tones: filters, a few feature values and their mean; the model's probability when the
/// ears are built here (no network either way).
@Suite struct SmartTurnTests {
    static func tones() -> [Float] {
        (0..<16_000).map { n in
            let t = Double(n) / 16_000
            return Float(0.3 * sin(2 * .pi * 440 * t) + 0.1 * sin(2 * .pi * 1234 * t))
        }
    }

    @Test func melFiltersAreWhispers() {
        let f = SmartTurnFeatures.filters, mels = SmartTurnFeatures.mels
        #expect(abs(f.reduce(0, +) - 1.9990241056257219) < 1e-6)
        for (bin, mel, want) in [(1, 0, 0.02486259490251541), (7, 7, 0.013935753144323826), (20, 20, 0.013890394009649754),
                                 (43, 40, 0.014735565520823002), (93, 60, 0.006591092795133591), (192, 79, 0.0031647116411477327)] {
            #expect(abs(f[bin * mels + mel] - want) < 1e-7)
        }
    }

    @Test func featuresMatchThePythonWorker() {
        let m = SmartTurnFeatures.logMel(SmartTurnFeatures.fit(Self.tones()))
        let frames = SmartTurnFeatures.frames
        #expect(m.count == SmartTurnFeatures.mels * frames)
        for (mel, frame, want) in [(0, 0, -0.12169104814529419), (10, 700, 1.709865689277649), (40, 750, -0.12169104814529419),
                                   (79, 799, -0.010442029684782028), (5, 100, -0.12169104814529419), (20, 790, -0.12169104814529419)] {
            #expect(abs(Double(m[mel * frames + frame]) - want) < 1e-4)
        }
        #expect(abs(m.map(Double.init).reduce(0, +) / Double(m.count) - -0.09182798695431336) < 1e-5)
    }

    @Test func probabilityMatchesThePythonWorker() throws {
        guard let ears = EarsRuntime.resolve(), let judge = SmartTurn(ears: ears) else { return }   // ears not built here
        let p = try #require(judge.completion(Self.tones()))
        #expect(abs(p - 0.3474663496017456) < 1e-3)
    }
}
