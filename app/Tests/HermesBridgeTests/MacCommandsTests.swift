import Testing
@testable import HermesBridge

@Suite struct MacCommandsTests {
    @Test func phrasesAfterTheName() {
        #expect(MacAction.parse("Вера, звук тише.") == .action(.volumeDown))
        #expect(MacAction.parse("вера погаси экран") == .action(.screenOff))
        #expect(MacAction.parse("Вера, тёмная тема!") == .action(.dark))
        #expect(MacAction.parse("Вера, открой Телеграм") == .open("телеграм"))
        #expect(MacAction.parse("Вера, запусти системные настройки") == .open("системные настройки"))
    }

    @Test func notACommand() {
        #expect(MacAction.parse("звук тише") == nil)               // not said to Vera
        #expect(MacAction.parse("Вера, звук тише пожалуйста") == nil) // the whole rest must be the phrase
        #expect(MacAction.parse("Вера") == nil)
        #expect(MacAction.parse("Вера, открой") == nil)
    }

    @Test func noPhraseTwice() {
        let all = MacAction.table.values.flatMap { $0 }
        #expect(Set(all).count == all.count)
        #expect(MacAction.shown.allSatisfy { MacAction.table[$0] != nil })
    }
}
