import Foundation

/// The Mac's hands — the tools of plugin vera-mac the core calls, with what each action does, for the board.
/// The actions are the plugin's own (`ACTIONS` in hermes-plugin/vera-mac/__init__.py, video.py and control.py — the
/// last one is `MacAction` itself); its tests check this table against them, so the board cannot drift from what works.
public enum MacTool: String, CaseIterable, Sendable {
    case browser = "mac_browser", video = "mac_video", control = "mac_control"

    public var title: String {
        switch self {
        case .browser: "браузер Веры на Маке"
        case .video: "монтаж шортсов на Маке"
        case .control: "сам Мак: звук, экран, приложения"
        }
    }

    public var actions: [(name: String, does: String)] {
        switch self {
        case .browser: [("open", "открыть окно"), ("show", "показать"), ("hide", "спрятать"), ("close", "закрыть"),
                        ("status", "что открыто"), ("layer", "страница в окне Веры"),
                        ("to_mac", "файл ядра → в браузер"), ("downloads", "что скачано"), ("from_mac", "скачанное → в ядро")]
        case .video: [("inbox", "записи и готовое"), ("transcribe", "фразы с таймингами"), ("render", "склейка 9:16, субтитры"),
                      ("send", "готовое — в Telegram")]
        case .control: MacAction.allCases.map { ($0.rawValue, $0.title) }
        }
    }
}
