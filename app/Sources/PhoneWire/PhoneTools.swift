import Foundation

/// Hermes' tools that reach the iPhone (plugin vera-phone): their names as Hermes knows them and what each does. The
/// registry the schemes show — on the phone (what came from Hermes and what the phone answered) and on the Mac board
/// (the iPhone's tools and their last calls). The phone takes the commands (`PhoneNavCommand`, `PhoneMusicCommand`) from the core itself (RPC `take`/`done`).
public enum PhoneTool: String, CaseIterable, Sendable {
    case route = "phone_route"
    case routeStatus = "phone_route_status"
    case routeStop = "phone_route_stop"
    case musicPlay = "phone_music_play"
    case musicControl = "phone_music_control"
    case musicStatus = "phone_music_status"

    public var title: String {
        switch self {
        case .route: "найти место и построить маршрут (сразу вести — по просьбе)"
        case .routeStatus: "сколько ехать, приезд, следующий манёвр — отвечает ядро по последнему состоянию телефона"
        case .routeStop: "закончить маршрут"
        case .musicPlay: "включить исполнителя, альбом или трек из медиатеки телефона"
        case .musicControl: "пауза, продолжить, дальше, назад"
        case .musicStatus: "что играет"
        }
    }

    /// Whether the phone itself does it (the status of a route is answered by the core from what the phone reported).
    public var reachesPhone: Bool { self != .routeStatus }

    /// The tool a navigator command came from (`route`, `start`, `stop`).
    public static func forNav(_ action: String) -> PhoneTool { action == "stop" ? .routeStop : .route }
    /// The tool a music command came from (`play`, `status`, or a control).
    public static func forMusic(_ action: String) -> PhoneTool {
        action == "play" ? .musicPlay : action == "status" ? .musicStatus : .musicControl
    }
}
