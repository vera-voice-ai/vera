// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Vera03",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .executable(name: "Vera", targets: ["Vera"]),
        // The phone app (phone/) links this: what the iPhone sensor and Vera say to each other.
        .library(name: "PhoneWire", targets: ["PhoneWire"]),
        // Hermes' gateway client and what Vera reads from it (sessions, the pulse) — the phone links it too, to talk to
        // the core on the server directly (docs/core-on-server.md); the Mac-only parts (processes, SSH) are #if os(macOS).
        .library(name: "HermesBridge", targets: ["HermesBridge"]),
        // Vera's UI kit: colours, type scale, the shared parts (module contour, cards, pills) and the kit window — Mac and phone.
        .library(name: "VeraKit", targets: ["VeraKit"]),
        // Vera's voice without Python: Silero v5 (ru) as ONNX plus its text side in Swift — the phone speaks with it.
        .library(name: "SileroVoice", targets: ["SileroVoice"]),
        // Vera's music library, the same on the Mac and the phone (tracks, «Моё любимое», artists, albums, queue).
        .library(name: "VeraMusic", targets: ["VeraMusic"]),
        // Listening mechanics shared by the Mac and the phone: the key word «Вера», the background transcript.
        .library(name: "VeraListen", targets: ["VeraListen"]),
    ],
    targets: [
        // No UI: where Hermes is, the gateway attach and WebSocket client, the vera-pulse journal, the lock check.
        .target(name: "HermesBridge", path: "Sources/HermesBridge"),
        // Vera's ears: the sherpa-onnx C library is loaded from the box at run time (no link-time dependency).
        .target(name: "CSherpa", path: "Sources/CSherpa", exclude: ["vendor"], publicHeadersPath: "include"),
        .target(name: "VeraListen", path: "Sources/VeraListen"),
        .target(name: "CVeraCatch", path: "Sources/CVeraCatch", publicHeadersPath: "include"),
        // SpeexDSP's echo canceller, vendored as source (scripts/vendor-speexdsp.sh, ears.lock.json → speexdsp): the ears
        // take Vera's own music out of the microphone.
        .target(name: "CSpeex", path: "Sources/CSpeex", exclude: ["COPYING"], sources: ["src"], publicHeadersPath: "include",
                cSettings: [.define("FLOATING_POINT"), .define("USE_KISS_FFT"), .define("EXPORT", to: ""),
                            .headerSearchPath("src"), .headerSearchPath("include"), .unsafeFlags(["-w"])]),
        .target(name: "VeraEars", dependencies: ["CSherpa", "CVeraCatch", "COnnx", "VeraListen", "SileroVoice", "CSpeex"], path: "Sources/VeraEars"),
        // The iPhone: what the phone app and the Mac's board share about it (the phone talks to the core itself).
        .target(name: "PhoneWire", path: "Sources/PhoneWire"),
        .target(name: "VeraKit", path: "Sources/VeraKit"),
        // onnxruntime's C API, nothing linked: the Mac loads the box's dylib, the phone hands over its framework's API.
        .target(name: "COnnx", path: "Sources/COnnx", exclude: ["vendor"], publicHeadersPath: "include"),
        .target(name: "SileroVoice", dependencies: ["COnnx"], path: "Sources/SileroVoice"),
        .target(name: "VeraMusic", path: "Sources/VeraMusic"),
        // The owner’s shorts (plugin vera-mac, mac_video): cut, frame 9:16, caption and clean the voice with the box's ffmpeg.
        .target(name: "VeraVideo", path: "Sources/VeraVideo"),
        .executableTarget(name: "Vera", dependencies: ["HermesBridge", "VeraEars", "PhoneWire", "VeraKit", "SileroVoice", "VeraMusic", "VeraVideo"], path: "Sources/Vera"),
        .testTarget(name: "HermesBridgeTests", dependencies: ["HermesBridge"], path: "Tests/HermesBridgeTests"),
        .testTarget(name: "VeraEarsTests", dependencies: ["VeraEars", "VeraListen", "CVeraCatch"], path: "Tests/VeraEarsTests"),
        .testTarget(name: "VeraVideoTests", dependencies: ["VeraVideo"], path: "Tests/VeraVideoTests"),
        .testTarget(name: "VeraMusicTests", dependencies: ["VeraMusic"], path: "Tests/VeraMusicTests"),
        .testTarget(name: "SileroVoiceTests", dependencies: ["SileroVoice"], path: "Tests/SileroVoiceTests",
                    resources: [.copy("golden.json")])
    ]
)
