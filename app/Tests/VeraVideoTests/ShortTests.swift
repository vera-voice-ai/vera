import Testing
@testable import VeraVideo

@Suite struct ShortTests {
    @Test func mergeJoinsCloseSpansAndPads() {
        let m = Short.merge([.init(5, 6), .init(1, 2), .init(2.1, 3)], pad: 0.05, joinGap: 0.2, duration: 5.5)
        #expect(m == [.init(0.95, 3.05), .init(4.95, 5.5)])
    }

    @Test func outputTimeSkipsCutPieces() {
        let spans: [Short.Span] = [.init(10, 12), .init(20, 23)]
        #expect(Short.outputTime(11, spans: spans) == 1)
        #expect(Short.outputTime(21, spans: spans) == 3)
        #expect(Short.outputTime(15, spans: spans) == nil)
    }

    @Test func captionsGroupWordsAndDropCutOnes() {
        let words: [Short.Word] = [.init("Где", 0, 0.3), .init("лежат", 0.3, 0.7), .init("твои", 0.7, 1.0),
                                   .init("данные?", 1.0, 1.5), .init("вырезано", 3, 3.5), .init("Мои", 5, 5.3)]
        let caps = Short.captions(words, spans: [.init(0, 2), .init(5, 6)])
        #expect(caps.map(\.text) == ["Где лежат твои", "данные?", "Мои"])
        #expect(caps[2].start > 2 && caps[2].start < 2.1)
        #expect(caps.allSatisfy { $0.end > $0.start })
    }

    @Test func assHasStyleAndSafeText() {
        let a = Short.ass([.init(start: 1.5, end: 62.25, text: "a{b}\\c")])
        #expect(a.contains("PlayResY: 1920"))
        #expect(a.contains("Dialogue: 0,0:00:01.50,0:01:02.25,Cap,,0,0,0,,a(b)c"))
    }

    @Test func frameFollowsTheShape() {
        #expect(Short.resolve(.auto, width: 1080, height: 1920) == .crop)
        #expect(Short.resolve(.auto, width: 1920, height: 1080) == .fit)
        #expect(Short.resolve(.fit, width: 1080, height: 1920) == .fit)
    }

    @Test func graphHasEveryPieceAndTheCleanVoice() {
        let g = Short.filterGraph(spans: [.init(1, 2), .init(3, 4)], frame: .fit, subtitles: "/tmp/a:b.ass")
        #expect(g.contains("concat=n=2:v=1:a=1"))
        #expect(g.contains("gblur"))
        #expect(g.contains("ass=filename='/tmp/a\\:b.ass'"))
        #expect(g.contains("loudnorm"))
    }

    @Test func probeReadsSizeRotationAndLength() {
        let log = """
          Duration: 00:01:02.50, start: 0.000000, bitrate: 9000 kb/s
          Stream #0:0[0x1](und): Video: hevc (Main) (hvc1 / 0x31637668), yuv420p(tv), 1920x1080, 8000 kb/s, 30 fps
              Side data:
                displaymatrix: rotation of -90.00 degrees
        """
        let p = Short.probe(log)
        #expect(p?.width == 1080 && p?.height == 1920)
        #expect(p?.duration == 62.5)
    }
}
