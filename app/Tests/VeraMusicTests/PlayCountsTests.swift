import Foundation
import Testing
@testable import VeraMusic

@Suite struct PlayCountsTests {
    @Test func thresholdIsHalfOrFourMinutes() {
        #expect(PlayCounts.threshold(length: 25) == nil)
        #expect(PlayCounts.threshold(length: 200) == 100)
        #expect(PlayCounts.threshold(length: 600) == 240)
    }

    @Test func countsAndSurvivesSave() {
        var c = PlayCounts()
        c.add("музыка/a.flac", at: Date(timeIntervalSince1970: 10))
        c.add("музыка/a.flac", at: Date(timeIntervalSince1970: 20))
        c.add("музыка/b.mp3")
        let url = FileManager.default.temporaryDirectory.appending(path: "plays-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        c.save(url)
        let back = PlayCounts.load(url)
        #expect(back.plays("музыка/a.flac") == 2)
        #expect(back.last("музыка/a.flac") == Date(timeIntervalSince1970: 20))
        #expect(back.total == 3)
        #expect(back.plays("нет") == 0)
    }
}
