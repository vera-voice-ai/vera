import Darwin
import SwiftUI

/// The phone's analyzers on the scheme, in the order the sound goes through them, each with the thresholds it runs
/// with now (the numbers live in `Ears` and `Conversation.vadThreshold`, nowhere else) — as on the Mac's «Уши».
struct PhoneAnalyzers: View {
    let talk: Conversation

    var body: some View {
        Part(title: "Анализаторы", tag: "iphone/ears · по пути звука", color: Palette.vera) {
            HStack(alignment: .top, spacing: 6) {
                analyzer("Silero VAD", talk.vadOn ? "речь" : (talk.on ? "тишина" : "—"), talk.vadOn ? Palette.human : Palette.ink.opacity(0.6),
                         "речь ≥ \(num(Conversation.vadThreshold(talk.hearingMode))) · режим «\(talk.hearingMode)»\nот \(num(Ears.minSpeech)) с · конец — тишина \(num(Ears.minSilence)) с\nзапас \(num(Double(Ears.prerollLimit) / Double(Ears.rate))) с · фраза до \(Ears.maxPhrase / Ears.rate) с")
                analyzer("GigaAM v4", talk.partialMs.map { "читает · \($0) мс" } ?? talk.last.map { "\($0.ms) мс на \(num($0.seconds)) с" } ?? "—",
                         Palette.ink.opacity(0.8),
                         "пофразово · на процессоре\nперечитывает каждые \(num(Double(Ears.partialEvery) / Double(Ears.rate))) с\n«Привет, Вера» — в первых \(Ears.wakeWindow / Ears.rate) с")
            }
            Text("Smart Turn на телефоне нет — конец фразы по тишине").font(.system(size: 7.5, design: .monospaced))
                .foregroundStyle(Palette.ink.opacity(0.42))
        }
    }

    private func analyzer(_ name: String, _ now: String, _ color: Color, _ tuning: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.system(size: 7.5, weight: .bold, design: .monospaced)).foregroundStyle(Palette.ink.opacity(0.55))
            Text(now).font(.system(size: 11, weight: .semibold)).foregroundStyle(color).lineLimit(1)
            Text(tuning).font(.system(size: 7.5, design: .monospaced)).foregroundStyle(Color.orange.opacity(0.75))
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(6)
        .background(Palette.ink.opacity(0.03), in: RoundedRectangle(cornerRadius: 7))
    }

    private func num<T: BinaryFloatingPoint>(_ x: T) -> String {
        let v = (Double(x) * 100).rounded() / 100
        return (v == v.rounded() ? String(Int(v)) : String(v)).replacingOccurrences(of: ".", with: ",")
    }
}

/// What Vera costs the phone: her process's CPU (all cores; 100 % = one core busy) and memory (the footprint iOS
/// counts against the app), measured every 2 s while the scheme is open, with the last two minutes as bars.
struct PhoneUsage: View {
    @State private var usage = ProcessUsage()

    var body: some View {
        Part(title: "Расход", tag: "iphone/process · процессор и память Веры", color: Palette.vera,
             state: usage.cpu.last.map { ("\(Int($0.rounded())) %", $0 > 80 ? Color.orange : Palette.ok) }) {
            HStack(alignment: .top, spacing: 6) {
                meter("ПРОЦЕССОР", usage.cpu.last.map { "\(Int($0.rounded())) %" } ?? "—", usage.cpu, top: 200,
                      foot: "100 % — одно ядро · ядер \(ProcessInfo.processInfo.activeProcessorCount)")
                meter("ПАМЯТЬ", usage.memory.last.map { "\(Int($0.rounded())) МБ" } ?? "—", usage.memory,
                      top: max(200, usage.memory.max() ?? 0),
                      foot: "из \(ProcessInfo.processInfo.physicalMemory / 1_048_576 / 1024) ГБ телефона")
            }
        }
        .task {
            while !Task.isCancelled {
                usage.sample()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func meter(_ title: String, _ value: String, _ series: [Double], top: Double, foot: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 7.5, weight: .bold, design: .monospaced)).foregroundStyle(Palette.ink.opacity(0.5))
            Text(value).font(.system(size: 14, weight: .semibold, design: .monospaced)).foregroundStyle(Palette.ink.opacity(0.9))
            HStack(alignment: .bottom, spacing: 1) {
                ForEach(Array(series.enumerated()), id: \.offset) { _, v in
                    Capsule().fill(Palette.vera.opacity(0.75)).frame(maxWidth: .infinity)
                        .frame(height: max(1.5, 22 * CGFloat(min(1, v / max(1, top)))))
                }
            }
            .frame(height: 22, alignment: .bottom)
            Text(foot).font(.system(size: 7.5, design: .monospaced)).foregroundStyle(Palette.ink.opacity(0.42)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(6)
        .background(Palette.ink.opacity(0.03), in: RoundedRectangle(cornerRadius: 7))
    }
}

/// The app's own CPU time and memory footprint, sampled by the scheme. CPU % is the CPU time since the last sample
/// over the wall time (several cores can make it more than 100).
@Observable final class ProcessUsage {
    static let keep = 60
    private(set) var cpu: [Double] = []
    private(set) var memory: [Double] = []
    @ObservationIgnored private var last: (cpu: Double, at: Date)?

    func sample() {
        let now = Date(), t = Self.cpuSeconds()
        if let last, now.timeIntervalSince(last.at) > 0.2 {
            append(&cpu, (t - last.cpu) / now.timeIntervalSince(last.at) * 100)
        }
        last = (t, now)
        if let mb = Self.footprintMB() { append(&memory, mb) }
    }

    private func append(_ series: inout [Double], _ v: Double) {
        series.append(v)
        if series.count > Self.keep { series.removeFirst(series.count - Self.keep) }
    }

    static func cpuSeconds() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1_000_000
    }

    /// `phys_footprint`: the memory iOS counts against the app (what Xcode's gauge shows).
    static func footprintMB() -> Double? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : nil
    }
}
