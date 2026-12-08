import Foundation
import Testing
@testable import HermesBridge

@Suite struct SlashOutcomeTests {
    func obj(_ s: String) -> JSONValue { try! JSONDecoder().decode(JSONValue.self, from: Data(s.utf8)) }

    /// The live `/help` answer of 2026-11-21.
    @Test func execShowsOutput() {
        #expect(SlashOutcome.from(obj(#"{"type":"exec","output":"📖 **Hermes Commands**"}"#), command: "help") == .show("📖 **Hermes Commands**"))
    }

    @Test func emptyOutputSaysSo() {
        #expect(SlashOutcome.from(obj(#"{"type":"exec"}"#), command: "title") == .show("/title: нет вывода"))
    }

    @Test func aliasSendSkillPrefill() {
        #expect(SlashOutcome.from(obj(#"{"type":"alias","target":"new"}"#), command: "reset") == .alias("new"))
        #expect(SlashOutcome.from(obj(#"{"type":"skill","message":"BODY","display":"/plan x"}"#), command: "plan")
                == .send(message: "BODY", display: "/plan x", notice: nil))
        #expect(SlashOutcome.from(obj(#"{"type":"send","message":"hi","notice":"queued"}"#), command: "retry")
                == .send(message: "hi", display: nil, notice: "queued"))
        #expect(SlashOutcome.from(obj(#"{"type":"prefill","message":"старый текст"}"#), command: "undo") == .prefill("старый текст", notice: nil))
        #expect(SlashOutcome.from(obj(#"{"type":"send"}"#), command: "x") == .problem("/x: пустое сообщение"))
    }
}

@Suite struct SpeechChunkerTests {
    @Test func speaksWholeSentencesAsTheyComplete() {
        var c = SpeechChunker()
        #expect(c.add("Привет! Сейчас посмо").isEmpty)  // «Привет!» is under the minimum: it waits
        #expect(c.add("трю, что в папке. Там три") == ["Привет! Сейчас посмотрю, что в папке."])
        #expect(c.add(" файла") .isEmpty)
        #expect(c.flush() == ["Там три файла"])
    }

    @Test func numbersAndEllipsisDoNotCut() {
        var c = SpeechChunker()
        #expect(c.add("Число пи равно 3.14 примерно, и это...").isEmpty)
        #expect(c.add(" важно. Дальше") == ["Число пи равно 3.14 примерно, и это... важно."])
    }

    @Test func stressMarksSurviveOnlyWhenKept() {
        // Silero v5_6 on the Mac: «**слово**» — emphasis, «*слово*» — a question's centre; other stars go.
        let t = "Это **очень** важно, ты *отправил* отклик? ***жирно*** и * звезда"
        #expect(SpeechChunker.speakable(t, keepStress: true) == "Это **очень** важно, ты *отправил* отклик? жирно и звезда")
        #expect(SpeechChunker.speakable(t) == "Это очень важно, ты отправил отклик? жирно и звезда")
        var c = SpeechChunker(keepStress: true)
        #expect(c.add("Ты уже *отправил* отклик в Альфа-Банк? Да") == ["Ты уже *отправил* отклик в Альфа-Банк?"])
    }

    @Test func markdownLinksCodeAndEmojiAreNotSpoken() {
        #expect(SpeechChunker.speakable("**Готово** ✅ см. [доку](https://x.y) и `ls`") == "Готово см. доку и ls")
        #expect(SpeechChunker.speakable("код:\n```\nrm -rf /\n```\nвсё") == "код: всё")
        #expect(SpeechChunker.speakable("тут https://opencode.ai/console") == "тут ссылка")
    }

    @Test func voiceApprovalOnlyShortPhrases() {
        #expect(VoiceApproval.parse("Да.") == .once)
        #expect(VoiceApproval.parse("нет") == .deny)
        #expect(VoiceApproval.parse("да, но сначала покажи") == nil)
    }
}

@Suite struct SpokenReplyTests {
    private func run(_ pieces: [String]) -> String {
        var s = SpokenReply()
        return pieces.map { s.add($0) }.joined() + s.finish()
    }

    @Test func taggedSpeaksOnlyTheLine() {
        #expect(run(["<sa", "y>Буфер положила в загрузки.</s", "ay>\n\nФайл: /Users/x/Downloads/a.txt"]) == "Буфер положила в загрузки.")
    }

    @Test func untaggedSpeaksAll() {
        #expect(run(["Привет", ", как дела?"]) == "Привет, как дела?")
        #expect(run(["<b>жирно</b>"]) == "<b>жирно</b>")
    }

    @Test func leadingSpaceAndUnclosedTag() {
        #expect(run(["\n <say>Готово", "."]) == "Готово.")
    }

    @Test func shownDropsTheTags() {
        #expect(SpokenReply.shown("<say>Готово.</say>\n\nПуть: /tmp/a") == "Готово.\n\nПуть: /tmp/a")
        #expect(SpokenReply.spoken("<say>Взяла, вернусь через полчаса.</say>\n\nПоручение: …") == "Взяла, вернусь через полчаса.")
        #expect(SpokenReply.spoken("Проверяю погоду…") == "Проверяю погоду…")
        #expect(SpokenReply.shown("<say>Гото") == "Гото")
        #expect(SpokenReply.shown("<sa") == "")
        #expect(SpokenReply.shown("a < b") == "a < b")
    }
}
