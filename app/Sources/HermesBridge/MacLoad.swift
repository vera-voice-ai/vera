import Darwin
import Foundation

/// The whole Mac's load, as the system counts it (not Vera's own share — that is `ProcessResources`): how many of the
/// cores are busy and how much memory is in use, out of how much. Memory «in use» is what Activity Monitor calls
/// «Memory Used»: app memory (anonymous pages) + wired + compressed; file cache is not counted — the system gives it
/// back on demand.
public enum MacLoad {
    public struct Ticks: Sendable, Equatable { public let busy: UInt64; public let total: UInt64 }
    public struct Reading: Sendable, Equatable {
        /// Busy cores, 0…`cores`.
        public let cpuBusy: Double
        public let cores: Int
        public let memoryUsed: UInt64
        public let memoryTotal: UInt64
    }

    public static func ticks() -> Ticks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard r == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks   // user, system, idle, nice
        let busy = UInt64(t.0) + UInt64(t.1) + UInt64(t.3)
        return Ticks(busy: busy, total: busy + UInt64(t.2))
    }

    public static func memoryUsed() -> UInt64? {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard r == KERN_SUCCESS else { return nil }
        let page = UInt64(getpagesize())
        let app = UInt64(vm.internal_page_count) &- min(UInt64(vm.internal_page_count), UInt64(vm.purgeable_count))
        return (app + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)) * page
    }

    /// Between two tick counts: busy share × cores.
    public static func busyCores(_ a: Ticks, _ b: Ticks, cores: Int) -> Double {
        guard b.total > a.total else { return 0 }
        return Double(b.busy &- a.busy) / Double(b.total - a.total) * Double(cores)
    }

    public static func read(previous: Ticks?) -> (Reading?, Ticks?) {
        let now = ticks()
        let cores = ProcessInfo.processInfo.activeProcessorCount
        guard let now, let previous, let mem = memoryUsed() else { return (nil, now) }
        return (Reading(cpuBusy: busyCores(previous, now, cores: cores), cores: cores, memoryUsed: mem,
                        memoryTotal: ProcessInfo.processInfo.physicalMemory), now)
    }

    /// «CPU 2,4/10 · MEM 18/32 ГБ».
    public static func text(_ r: Reading) -> (cpu: String, mem: String) {
        let gb = 1_073_741_824.0
        let cpu = String(format: "%.1f", r.cpuBusy).replacingOccurrences(of: ".", with: ",")
        return ("\(cpu)/\(r.cores)", "\(Int((Double(r.memoryUsed) / gb).rounded()))/\(Int((Double(r.memoryTotal) / gb).rounded())) ГБ")
    }
}
