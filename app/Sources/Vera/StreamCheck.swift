import Foundation
import VeraEars

/// `Vera --stream-check`: GigaAM v4 streaming in Swift against Sber's own ONNX streamer — the model's sample in
/// 100 ms packets, as the export's golden run did (scripts/ears-stream/export.py → golden.json). Prints both texts
/// and the time; exits 1 when they differ.
enum StreamCheck {
    static func run() -> Int32 {
        guard let rt = EarsRuntime.resolve(), let dir = rt.streamDir else {
            print("нет потоковой GigaAM: scripts/build-ears-stream.sh"); return 1
        }
        struct Golden: Decodable { let sample: String; let packet_samples: Int; let text: String }
        let goldenURL = [dir.appending(path: "golden.json"), dir.appending(path: "out/golden.json")]
            .first { FileManager.default.fileExists(atPath: $0.path) }
        guard let goldenURL, let golden = try? JSONDecoder().decode(Golden.self, from: Data(contentsOf: goldenURL)) else {
            print("нет golden.json рядом с \(dir.path)"); return 1
        }
        let sample = rt.root.appending(path: "models/gigaam/test_wavs/\(golden.sample)")
        do {
            let audio = try AudioInput.readFile(sample)
            let t0 = Date()
            let r = try GigaAMStreamRecognizer(dir: dir, onnxruntime: rt.onnxruntime)
            let load = Date().timeIntervalSince(t0)
            r.begin()
            var i = 0, first: Double?
            let t1 = Date()
            while i < audio.count {
                let part = Array(audio[i..<min(i + golden.packet_samples, audio.count)])
                if let text = r.feed(part) {
                    if first == nil { first = Double(i + part.count) / 16_000 }
                    print(String(format: "  [%5.2f с] %@", Double(i + part.count) / 16_000, text))
                }
                i += golden.packet_samples
            }
            let text = r.end()
            let work = Date().timeIntervalSince(t1)
            print(String(format: "  загрузка %.2f с · работа %.2f с на %.2f с звука", load, work, Double(audio.count) / 16_000))
            print("  Swift:   \(text)")
            print("  эталон:  \(golden.text.trimmingCharacters(in: .whitespaces))")
            let same = text == golden.text.trimmingCharacters(in: .whitespaces)
            print(same ? "  ✓ совпало" : "  ✗ расходится")
            return same ? 0 : 1
        } catch {
            print("ошибка: \(error.localizedDescription)"); return 1
        }
    }
}
