import COnnx
import Foundation

/// GigaAM v4 streaming on the box's onnxruntime — the official streaming export (scripts/build-ears-stream.sh,
/// ears.lock.json → stream) run the way Sber's own ONNX streamer runs it (gigaam/onnx_utils.py, streaming.py):
///
///   audio → mel (the model's own extractor as a graph) → frames wait until a chunk is full (future context) →
///   frontend (its states) → encoder step (its caches, position) → RNN-T greedy: predictor (LSTM) + joint per frame.
///
/// One phrase at a time (`PhraseRecognizer`): the text grows with every chunk, nothing is read twice. Only the e2e
/// head (with punctuation) runs. Not thread-safe: the ears' queue owns it. Checked against Sber's own ONNX streamer
/// on the same int8 graphs by `Vera --stream-check` (word for word).
public final class GigaAMStreamRecognizer: PhraseRecognizer {
    struct Spec: Decodable {
        struct Graph: Decodable { let file: String; let states: [State]? }
        struct State: Decodable { let shape: [Int]; let dtype: String }
        struct IO: Decodable { let inputs: [String]; let outputs: [String] }
        let n_fft: Int, hop: Int, features: Int, chunk_frames: Int, subsampling_factor: Int
        let frontend: Graph, step: Graph, states: [State]
        let decoder: String, joint: String
        let pred_rnn_layers: Int, pred_hidden: Int, max_symbols: Int, blank: Int
        let io: [String: IO]
    }
    struct Tokens: Decodable { let pieces: [String]; let blank: Int }

    /// A float or int64 tensor kept between calls (caches, states).
    struct Tensor {
        var floats: [Float] = []
        var ints: [Int64] = []
        var shape: [Int64]
        var isInt: Bool
        static func zeros(_ s: Spec.State) -> Tensor {
            let n = s.shape.reduce(1, *)
            let isInt = s.dtype.hasPrefix("int")
            return Tensor(floats: isInt ? [] : [Float](repeating: 0, count: n), ints: isInt ? [Int64](repeating: 0, count: n) : [],
                          shape: s.shape.map(Int64.init), isInt: isInt)
        }
    }

    enum Failure: LocalizedError {
        case files(String), run(String)
        var errorDescription: String? {
            switch self {
            case .files(let m): "поток GigaAM: \(m)"
            case .run(let m): "поток GigaAM: \(m)"
            }
        }
    }

    private let spec: Spec
    private let pieces: [String]
    private let mel, frontend, step, decoder, joint: OpaquePointer

    // The stream: the wave not yet turned into mel, mel frames not yet a whole chunk, the encoder's and the
    // predictor's state, the tokens so far.
    private var wave: [Float] = []
    private var pendingMel: [[Float]] = []          // per feature: frames
    private var front: [Tensor] = []
    private var caches: [Tensor] = []
    private var position: Int64 = 0
    private var cacheValid: Int64 = 0
    private var hidden: ([Float], [Float])
    private var previous: Int?
    private var prediction: [Float]?
    private var predictionHidden: ([Float], [Float])?
    private var tokens: [Int] = []
    private var shown = ""

    /// `dir` — the export's folder (`ears/stream` in the box).
    /// How far ahead the encoder looks, in encoder frames (the export's future context: 640 ms on Vera's voice —
    /// on the owner's recordings closest to the offline model and the least work; 160 ms lost first words).
    private let chunkFrames: Int

    public init(dir: URL, onnxruntime: URL, threads: Int32 = 2) throws {
        if vera_onnx_load(onnxruntime.path) != 0 { throw Failure.files(String(cString: vera_onnx_error())) }
        guard let s = try? JSONDecoder().decode(Spec.self, from: Data(contentsOf: dir.appending(path: "stream.json"))),
              let t = try? JSONDecoder().decode(Tokens.self, from: Data(contentsOf: dir.appending(path: "tokens.json")))
        else { throw Failure.files("нет stream.json или tokens.json в \(dir.path)") }
        spec = s; pieces = t.pieces
        chunkFrames = s.chunk_frames
        func open(_ name: String) throws -> OpaquePointer {
            guard let p = vera_onnx_open(dir.appending(path: name).path, threads) else {
                throw Failure.files("\(name): \(String(cString: vera_onnx_error()))")
            }
            return OpaquePointer(p)
        }
        mel = try open("mel.onnx"); frontend = try open(s.frontend.file); step = try open(s.step.file)
        decoder = try open(s.decoder); joint = try open(s.joint)
        let h = [Float](repeating: 0, count: s.pred_rnn_layers * s.pred_hidden)
        hidden = (h, h)
        begin()
    }

    deinit {
        for p in [mel, frontend, step, decoder, joint] { vera_onnx_close(UnsafeMutableRawPointer(p)) }
    }

    public func begin() {
        wave.removeAll(keepingCapacity: true)
        pendingMel = Array(repeating: [], count: spec.features)
        front = (spec.frontend.states ?? []).map(Tensor.zeros)
        caches = spec.states.map(Tensor.zeros)
        position = 0; cacheValid = 0
        let h = [Float](repeating: 0, count: spec.pred_rnn_layers * spec.pred_hidden)
        hidden = (h, h)
        previous = nil; prediction = nil; predictionHidden = nil
        tokens.removeAll(keepingCapacity: true)
        shown = ""
    }

    public func feed(_ samples: [Float]) -> String? {
        do {
            try push(samples, final: false)
        } catch {
            NSLog("VERA-EARS %@", error.localizedDescription)
            return nil
        }
        let text = Self.text(tokens, pieces)
        guard text != shown else { return nil }
        shown = text
        return text
    }

    public func end() -> String {
        do { try push([], final: true) } catch { NSLog("VERA-EARS %@", error.localizedDescription) }
        shown = Self.text(tokens, pieces)
        return shown
    }

    /// SentencePiece pieces to text: «▁» starts a word; byte pieces (<0xNN>) are bytes of UTF-8.
    static func text(_ ids: [Int], _ pieces: [String]) -> String {
        var bytes: [UInt8] = []
        for id in ids where id >= 0 && id < pieces.count {
            let p = pieces[id]
            if p.count == 6, p.hasPrefix("<0x"), p.hasSuffix(">"), let b = UInt8(p.dropFirst(3).dropLast(), radix: 16) {
                bytes.append(b)
            } else {
                bytes += Array(p.replacingOccurrences(of: "\u{2581}", with: " ").utf8)
            }
        }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    // MARK: The stream

    private func push(_ samples: [Float], final: Bool) throws {
        wave += samples
        // Mel for the whole frames the wave holds now (center=False: a frame needs n_fft samples).
        let frames = wave.count >= spec.n_fft ? (wave.count - spec.n_fft) / spec.hop + 1 : 0
        if frames > 0 {
            let count = (frames - 1) * spec.hop + spec.n_fft
            let m = try melOf(Array(wave[0..<count]))
            for f in 0..<spec.features { pendingMel[f] += m[f] }
            wave.removeFirst(frames * spec.hop)
        }
        // A whole chunk of mel frames (future context), or everything at the end.
        let size = spec.subsampling_factor * chunkFrames
        let total = pendingMel.first?.count ?? 0
        let ready = final ? total : total / size * size
        guard ready > 0 else { return }
        let physical = (ready + size - 1) / size * size
        var features = [Float](repeating: 0, count: spec.features * physical)
        for f in 0..<spec.features {
            for t in 0..<ready { features[f * physical + t] = pendingMel[f][t] }
            pendingMel[f].removeFirst(ready)
        }
        let (encoded, dim, length) = try encode(features, frames: physical, count: ready)
        try decode(encoded, dim: dim, frames: length)
    }

    private func melOf(_ samples: [Float]) throws -> [[Float]] {
        let out = try run(mel, [("wave", .floats(samples), [1, Int64(samples.count)])], outputs: ["mel"])
        let t = out[0]
        let frames = Int(t.shape[2])
        return (0..<spec.features).map { f in Array(t.floats[(f * frames)..<((f + 1) * frames)]) }
    }

    private func encode(_ features: [Float], frames: Int, count: Int) throws -> ([Float], Int, Int) {
        let fio = spec.io[spec.frontend.file]!, sio = spec.io[spec.step.file]!
        // Frontend: features, their real length, its states.
        var inputs: [(String, Value, [Int64])] = [
            (fio.inputs[0], .floats(features), [1, Int64(spec.features), Int64(frames)]),
            (fio.inputs[1], .ints([Int64(count)]), [1]),
        ]
        for (i, t) in front.enumerated() { inputs.append((fio.inputs[2 + i], t.isInt ? .ints(t.ints) : .floats(t.floats), t.shape)) }
        let f = try run(frontend, inputs, outputs: fio.outputs)
        let pre = f[0], valid = f[1]
        front = Array(f[2...]).map { Tensor(floats: $0.floats, ints: $0.ints, shape: $0.shape, isInt: $0.isInt) }
        // Step: the frontend's output, its length, the context, where the stream is, the caches.
        var sin: [(String, Value, [Int64])] = [
            (sio.inputs[0], .floats(pre.floats), pre.shape),
            (sio.inputs[1], .ints(valid.ints), valid.shape),
        ]
        var k = 2
        if sio.inputs.contains("context_frames") {
            sin.append(("context_frames", .ints([Int64(chunkFrames)]), [1])); k += 1
        }
        sin.append((sio.inputs[k], .ints([position]), [1])); k += 1
        sin.append((sio.inputs[k], .ints([cacheValid]), [1])); k += 1
        for (i, t) in caches.enumerated() { sin.append((sio.inputs[k + i], t.isInt ? .ints(t.ints) : .floats(t.floats), t.shape)) }
        let s = try run(step, sin, outputs: sio.outputs)
        let encoded = s[0], length = Int(s[1].ints.first ?? 0)
        position = s[2].ints.first ?? position
        cacheValid = s[3].ints.first ?? cacheValid
        caches = Array(s[4...]).map { Tensor(floats: $0.floats, ints: $0.ints, shape: $0.shape, isInt: $0.isInt) }
        // encoded: [1, D, T]
        return (encoded.floats, Int(encoded.shape[1]), min(length, Int(encoded.shape[2])))
    }

    /// RNN-T greedy over the new frames, as RNNTGreedyDecoding.decode with window 1: a blank moves to the next frame,
    /// a token feeds the predictor; at most `max_symbols` tokens per frame.
    private func decode(_ encoded: [Float], dim: Int, frames: Int) throws {
        guard frames > 0 else { return }
        let total = encoded.count / dim
        var t = 0, repeats = 0
        while t < frames {
            if prediction == nil { try predict() }
            var frame = [Float](repeating: 0, count: dim)
            for d in 0..<dim { frame[d] = encoded[d * total + t] }
            let token = try best(frame)
            if token == spec.blank {
                t += 1; repeats = 0
                continue
            }
            tokens.append(token)
            previous = token
            if let ph = predictionHidden { hidden = ph }
            prediction = nil; predictionHidden = nil
            repeats += 1
            if repeats >= spec.max_symbols { t += 1; repeats = 0 }
        }
    }

    private func predict() throws {
        let io = spec.io[spec.decoder]!
        let label = Int64(previous ?? spec.blank)
        let shape: [Int64] = [Int64(spec.pred_rnn_layers), 1, Int64(spec.pred_hidden)]
        let fresh = previous == nil
        let zero = [Float](repeating: 0, count: spec.pred_rnn_layers * spec.pred_hidden)
        let out = try run(decoder, [(io.inputs[0], .ints([label]), [1, 1]),
                                    (io.inputs[1], .floats(fresh ? zero : hidden.0), shape),
                                    (io.inputs[2], .floats(fresh ? zero : hidden.1), shape)], outputs: io.outputs)
        prediction = out[0].floats
        predictionHidden = (out[1].floats, out[2].floats)
    }

    private func best(_ frame: [Float]) throws -> Int {
        let io = spec.io[spec.joint]!
        guard let p = prediction else { return spec.blank }
        let out = try run(joint, [(io.inputs[0], .floats(frame), [1, Int64(frame.count), 1]),
                                  (io.inputs[1], .floats(p), [1, Int64(p.count), 1])], outputs: [io.outputs[0]])
        let logits = out[0].floats
        var bi = 0, bv = -Float.infinity
        for (i, v) in logits.enumerated() where v > bv { bv = v; bi = i }
        return bi
    }

    // MARK: onnxruntime

    enum Value { case floats([Float]), ints([Int64]) }

    private func run(_ session: OpaquePointer, _ inputs: [(String, Value, [Int64])], outputs: [String]) throws -> [Tensor] {
        // Own copies of every name, buffer and shape for the call (no pointer outlives its closure).
        let names = inputs.map { strdup($0.0)! } + outputs.map { strdup($0)! }
        var buffers: [UnsafeMutableRawPointer] = []
        defer { names.forEach { free($0) }; buffers.forEach { $0.deallocate() } }
        func copy<T>(_ a: [T]) -> UnsafeMutableRawPointer {
            let bytes = max(1, a.count * MemoryLayout<T>.stride)
            let p = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 16)
            a.withUnsafeBytes { if let b = $0.baseAddress { p.copyMemory(from: b, byteCount: $0.count) } }
            buffers.append(p)
            return p
        }
        var ins: [vera_onnx_input] = []
        for (i, inp) in inputs.enumerated() {
            let data: UnsafeMutableRawPointer, type: Int32
            switch inp.1 {
            case .floats(let f): data = copy(f); type = Int32(VERA_ONNX_FLOAT)
            case .ints(let v): data = copy(v); type = Int32(VERA_ONNX_INT64)
            }
            let shape = copy(inp.2).assumingMemoryBound(to: Int64.self)
            ins.append(vera_onnx_input(name: names[i], type: type, data: data, shape: shape, rank: Int32(inp.2.count)))
        }
        let outNames: [UnsafePointer<CChar>?] = names[inputs.count...].map { UnsafePointer($0) }
        var outs = [vera_onnx_tensor](repeating: vera_onnx_tensor(), count: outputs.count)
        let rc = outNames.withUnsafeBufferPointer { on in
            vera_onnx_run_any(UnsafeMutableRawPointer(session), ins, Int32(ins.count), on.baseAddress, &outs, Int32(outs.count))
        }
        guard rc == 0 else { throw Failure.run(String(cString: vera_onnx_error())) }
        defer { for o in outs { vera_onnx_free_any(o.data) } }
        var result: [Tensor] = []
        for o in outs {
            let shape = withUnsafeBytes(of: o.shape) { Array($0.bindMemory(to: Int64.self).prefix(Int(o.rank))) }
            let n = Int(o.count)
            if o.type == Int32(VERA_ONNX_INT64) {
                let p = o.data.assumingMemoryBound(to: Int64.self)
                result.append(Tensor(ints: Array(UnsafeBufferPointer(start: p, count: n)), shape: shape, isInt: true))
            } else {
                let p = o.data.assumingMemoryBound(to: Float.self)
                result.append(Tensor(floats: Array(UnsafeBufferPointer(start: p, count: n)), shape: shape, isInt: false))
            }
        }
        return result
    }
}
