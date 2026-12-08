import Testing
@testable import VeraEars

@Suite struct TimedTranscriptTests {
    @Test func wordsFromGigaAMTokens() {
        let toks: [(String, Float)] = [(" ", 0), ("Е", 0.1), ("щ", 0.15), ("ё", 0.2), (" до", 0.4), (",", 0.5), (" ", 0.6), ("т", 0.7), ("ого", 0.8)]
        let w = TimedTranscriber.words(toks, text: "Ещё до, того", start: 10, end: 11)
        #expect(w.map(\.w) == ["Ещё", "до,", "того"])
        #expect(w[0].start == 10.1 && w[1].start == 10.4 && w[2].end == 11)
    }

    @Test func fillers() {
        #expect(TimedTranscriber.isFiller("э-э-э,"))
        #expect(TimedTranscriber.isFiller("Аа."))
        #expect(!TimedTranscriber.isFiller("мне"))
    }

    @Test func splitAtSentencesAndFillers() {
        let ws = ["Привет.", "э-э,", "Это", "Вера"].enumerated().map { TimedWord(w: $1, start: Double($0), end: Double($0) + 1) }
        let parts = TimedTranscriber.split(ws, start: 0, end: 4)
        #expect(parts.map { $0.words.map(\.w).joined(separator: " ") } == ["Привет.", "э-э,", "Это Вера"])
        #expect(parts[0].start == 0 && parts[1].start == 0.94 && parts.last?.end == 4)
    }
}
