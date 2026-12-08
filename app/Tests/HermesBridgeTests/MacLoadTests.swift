import Testing
@testable import HermesBridge

@Suite struct MacLoadTests {
    @Test func busyCoresAndText() {
        let a = MacLoad.Ticks(busy: 100, total: 1000), b = MacLoad.Ticks(busy: 340, total: 2000)
        #expect(abs(MacLoad.busyCores(a, b, cores: 10) - 2.4) < 0.001)
        #expect(MacLoad.busyCores(b, b, cores: 10) == 0)
        let t = MacLoad.text(.init(cpuBusy: 2.4, cores: 10, memoryUsed: 18 << 30, memoryTotal: 32 << 30))
        #expect(t.cpu == "2,4/10" && t.mem == "18/32 ГБ")
    }

    @Test func readsThisMac() {
        #expect(MacLoad.ticks() != nil)
        #expect((MacLoad.memoryUsed() ?? 0) > 0)
    }
}
