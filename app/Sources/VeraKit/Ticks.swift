import SwiftUI

public extension TimelineSchedule where Self == PeriodicTimelineSchedule {
    /// A tick every `seconds`, counted from a fixed moment. `.periodic(from: .now, …)` written in a body is a new
    /// schedule on every pass (a new start), so SwiftUI redraws the timeline at once and asks for the next frame — on
    /// the Mac's board that turned a once-a-second clock into ~85 passes over the whole board a second at rest.
    static func every(_ seconds: TimeInterval) -> PeriodicTimelineSchedule {
        .periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: seconds)
    }
}
