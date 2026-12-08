import Foundation

/// The ears' thresholds in one place: what the live ears run with and what the board shows on the analyzers
/// («Уши» on the MacBook tile). Mechanics, not meaning — tune them here, nowhere else.
public enum EarsTuning {
    /// Silero VAD: speech probability from which a window is speech; below `vadNegative` it is silence again
    /// (sherpa-onnx: threshold − 0.15).
    public static let vadThreshold: Float = 0.5
    public static var vadNegative: Float { max(0.01, vadThreshold - 0.15) }
    /// Speech must last this long in a row before the VAD says «speech» (s).
    public static let minSpeech: Float = 0.25
    /// Silence that ends a phrase (s): short when Smart Turn confirms the end, longer without it.
    public static let silenceWithTurn: Float = 0.3
    public static let silenceWithoutTurn: Float = 0.5
    /// A phrase is cut at this length (s).
    public static let maxPhrase: Float = 20
    /// Sound kept before the VAD says «speech» (s): `Listener.prerollSamples`.
    public static let preroll = 0.6
    /// Smart Turn: from this probability the phrase is finished; below it the phrase waits `turnHold` seconds more
    /// for the speaker to go on. The judge hears the last `turnWindow` seconds.
    public static let turnFinishedAt = 0.5
    public static let turnHold = 1.2
    public static let turnWindow = 8
}
