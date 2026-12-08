import Foundation

// What the iPhone app and Vera share about the phone (the app talks to the core on the server itself,
// docs/core-on-server.md; the Mac's door for phones is gone since 2026-11-30): the conversation's items and state,
// what Hermes does in the phone's session, the navigator's state, and the requests Hermes' phone tools make.

/// Hermes asks the phone's player: `play` (`query` — an artist, an album or a track, as said; empty — «Моё любимое»),
/// `pause`, `resume`, `next`, `previous`, `status` (what plays now).
public struct PhoneMusicCommand: Codable, Equatable, Sendable {
    public let id: String
    public let action: String
    public let query: String?
    public init(id: String, action: String, query: String? = nil) {
        self.id = id; self.action = action; self.query = query
    }
}

/// Hermes asks the phone's navigator: `route` (find the place, build the route; `start` — and go),
/// `start` (go along the route that is built), `stop` (end the guidance, clear the route).
public struct PhoneNavCommand: Codable, Equatable, Sendable {
    public let id: String
    public let action: String
    public let destination: String?
    public let start: Bool
    public init(id: String, action: String, destination: String? = nil, start: Bool = false) {
        self.id = id; self.action = action; self.destination = destination; self.start = start
    }
}

/// The phone's navigator as it is now: `idle`, `routing`, `ready`, `guiding`, `arrived`, `failed`, or `unavailable`
/// (no Google key on the phone).
public struct PhoneNav: Codable, Equatable, Sendable {
    public let phase: String
    public let destination: String?
    public let address: String?
    public let remainingSeconds: Double?
    public let remainingMeters: Double?
    public let nextStep: String?
    public let problem: String?
    public let at: Double
    public init(phase: String, destination: String?, address: String?, remainingSeconds: Double?, remainingMeters: Double?,
                nextStep: String?, problem: String?, at: Double) {
        self.phase = phase; self.destination = destination; self.address = address; self.remainingSeconds = remainingSeconds
        self.remainingMeters = remainingMeters; self.nextStep = nextStep; self.problem = problem; self.at = at
    }
}

public struct PhoneItem: Codable, Equatable, Sendable, Identifiable {
    public enum Role: String, Codable, Sendable { case user, assistant, tool, notice, output, error }
    public let id: Int
    public let role: Role
    public let text: String
    public let done: Bool
    public init(id: Int, role: Role, text: String, done: Bool) { self.id = id; self.role = role; self.text = text; self.done = done }
}

public struct PhoneState: Codable, Equatable, Sendable {
    /// Vera is attached to Hermes' gateway.
    public let connected: Bool
    /// Hermes is working on a turn.
    public let running: Bool
    public let thinking: String?
    public init(connected: Bool, running: Bool, thinking: String?) { self.connected = connected; self.running = running; self.thinking = thinking }
}

/// Hermes as the phone's board shows it: real data from the pulse of the phone's own session, never a guess.
public struct PhoneHermes: Codable, Equatable, Sendable {
    public struct Step: Codable, Equatable, Sendable {
        /// `llm`, `tool`, `subagent`, `human`.
        public let kind: String
        public let name: String
        public let ms: Double?
        public let ok: Bool
        public let at: Double
        public init(kind: String, name: String, ms: Double?, ok: Bool, at: Double) {
            self.kind = kind; self.name = name; self.ms = ms; self.ok = ok; self.at = at
        }
    }
    public let model: String?
    public let provider: String?
    /// In flight now in this session: "думает" or a tool's name.
    public let now: [String]
    public let turns: Int
    public let llmCalls: Int
    public let toolCalls: Int
    /// The last finished steps of this session, oldest first.
    public let steps: [Step]
    public init(model: String?, provider: String?, now: [String], turns: Int, llmCalls: Int, toolCalls: Int, steps: [Step]) {
        self.model = model; self.provider = provider; self.now = now
        self.turns = turns; self.llmCalls = llmCalls; self.toolCalls = toolCalls; self.steps = steps
    }
}
