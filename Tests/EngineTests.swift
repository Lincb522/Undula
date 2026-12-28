import AppKit
import SwiftUI
import XCTest
@testable import Qifu

final class EngineTests: XCTestCase {
    private func frame(_ time: Double, cpu: Double = 20, watts: Double? = 36, starts: Bool = false) -> MachineSample {
        var power = PowerReading()
        power.systemWatts = watts
        return MachineSample(date: Date(timeIntervalSince1970: time), cpu: cpu, systemCPU: 4,
            memoryGB: 9, totalGB: 24, pressure: "正常", downMB: 0, upMB: 0, networkName: "en0",
            battery: 80, powerWatts: nil, powerState: "电池供电", availableDiskGB: 80, thermal: "正常",
            powerDetails: power, beginsSampling: starts)
    }
    func testCoreWeightingAndRebase() throws {
        let base = CPUTicks(user: 10, system: 5, idle: 0, nice: 0)
        let a = ProcessorFrame(ticks: [base,base], fallback: false)
        let end = [CPUTicks(user: 95, system: 10, idle: 0, nice: 0), CPUTicks(user: 10, system: 5, idle: 10, nice: 0)]
        let b = ProcessorFrame(ticks: end, fallback: false)
        let reading = try XCTUnwrap(b.load(since: a))
        XCTAssertEqual(reading.busy,90)
        XCTAssertEqual(reading.system,5)
        XCTAssertNil(a.load(since: b))
        XCTAssertNil(a.load(since: a))
        XCTAssertNil(b.load(since: ProcessorFrame(ticks: [base], fallback: false)))
        XCTAssertNil(b.load(since: ProcessorFrame(ticks: end, fallback: true)))
        let wrap = ProcessorFrame(ticks: [.init(user: .max, system: 5, idle: 0, nice: 0)], fallback: false)
        XCTAssertEqual(ProcessorFrame(ticks: [base], fallback: false).load(since: wrap)?.busy, 100)
    }
    func testCostIsSingleCoreAndNetworkIdentityIsStable() throws {
        let base = EngineCostSample(uptime: 1, cpuSeconds: 4, footprint: nil)
        let high = EngineCostSample(uptime: 3, cpuSeconds: 7, footprint: nil)
        XCTAssertEqual(high.percent(since: base), 150)
        XCTAssertNil(base.percent(since: high))
        XCTAssertNil(EngineCostSample(uptime: 11, cpuSeconds: 7, footprint: nil).percent(since: base))
        let a = NetworkCounters(interfaces: ["en1": .init(received: 1, sent: 1, index: 2)])
        let b = NetworkCounters(interfaces: ["en1": .init(received: 4, sent: 6, index: 3)])
        XCTAssertNil(b.rates(since: a, seconds: 1))
        XCTAssertNil(b.rates(since: b, seconds: .infinity))
    }
    @MainActor func testManualProcessRefreshCompletesAndDoesNotKeepPolling() async throws {
        let center = TaskCenter()
        let job = Task { await center.watch(xcode: false, continuous: false) }
        defer { job.cancel() }
        let timeout = Task { try await Task.sleep(for: .seconds(3)); job.cancel() }
        await job.value
        timeout.cancel()
        XCTAssertFalse(job.isCancelled)
        XCTAssertNotNil(center.snapshotDate)
        XCTAssertTrue(center.rows.contains { $0.id.pid == getpid() && $0.cpu != nil })
        XCTAssertFalse(center.loadingHistory)
    }

    func testReadOnlyLiveEngineAndReset() async throws {
        let engine = MonitoringEngine()
        let a = await engine.sample(includeHardware: true)
        XCTAssertTrue(a.beginsSampling)
        XCTAssertNil(a.cpu)
        try await Task.sleep(for: .milliseconds(550))
        let b = await engine.sample(includeHardware: true)
        XCTAssertTrue((0...100).contains(try XCTUnwrap(b.cpu)))
        XCTAssertNotNil(b.engine?.cpu)
        XCTAssertNotNil(b.memoryDetails)
        XCTAssertTrue((b.engine?.footprint ?? 0) > 0)
        XCTAssertEqual(b.engine?.cores, b.hardware.cores.count)
        await engine.reset()
        let c = await engine.sample()
        XCTAssertNil(c.cpu)
        XCTAssertNil(c.engine?.cpu)
        XCTAssertNil(c.downMB)
    }
    func testLoadEventsRequireSustainedLoadAndSeparateRuns() throws {
        var rows = (0...7).map { frame(Double($0), cpu: 85) }
        XCTAssertTrue(LoadEvent.recent(rows).isEmpty)
        var high = frame(8, cpu: 98)
        high.loadHint = LoadHint(name: "Demo", cpu: 180, sampledAt: high.date)
        rows.append(high)
        rows.append(frame(9,cpu: 100, starts: true))
        let event = try XCTUnwrap(LoadEvent.recent(rows).first)
        XCTAssertEqual(event.peak,98)
        XCTAssertEqual(event.hint,"Demo")
        XCTAssertEqual(event.end, high.date)
        XCTAssertNil(event.disk)
    }
    func testBuildEnergyRequiresCompleteIntervalsAndClipsBoundaries() throws {
        let build = BuildRecord(id: URL(fileURLWithPath:"/fixture"),project:"Test",scheme:"Mac",testing:false,
            date: Date(timeIntervalSince1970: 3), duration: 10, warnings: 0, errors: 0, failures: nil, status:"成功")
        let full = BuildWindow(build,history:[frame(0),frame(5),frame(10),frame(15,cpu: 92)])
        XCTAssertEqual(try XCTUnwrap(full.wattHours),0.1,accuracy:0.00001)
        XCTAssertEqual(full.peakCPU,20)
        XCTAssertEqual(full.coverage,1)
        let gap = BuildWindow(build,history:[frame(0),frame(5),frame(10,starts:true),frame(15)])
        XCTAssertEqual(gap.coverage,0.5)
        XCTAssertNil(gap.wattHours)
        XCTAssertNil(BuildWindow(build,history:[frame(0),frame(5,watts:nil),frame(10),frame(15)]).wattHours)
    }
    func testSleepEndpointsAndPrivacy() {
        var log = RestHistory()
        let now = Date()
        let hint = LoadHint(name: "Example", cpu: 60, sampledAt: now)
        var power = PowerReading()
        power.percentage = 85
        power.onBattery = true
        log.begin(at: now, power: power, hint: hint)
        power.percentage = 80
        log.end(at: now.addingTimeInterval(3600), power: power)
        XCTAssertEqual(log.sessions.first?.flagged, true)
        XCTAssertEqual(log.sessions.first?.hint, "Example")
        log.forgetNames()
        XCTAssertNil(log.sessions.first?.hint)
        log.begin(at: now, power: power, hint: nil)
        power.onBattery = false
        log.end(at: now.addingTimeInterval(1234), power: power)
        XCTAssertEqual(log.sessions.count,1)
    }
    @MainActor func testFileCacheIsSeparateAndCannotInventReleasedBytes() async throws {
        for outcome: SystemCacheResult in [.cancelled,.completed,.failed(8),.unavailable] {
            var count = 0
            let cleaner = MemoryCleaner(footprint: { XCTFail(); return nil }, releaseLocal: {
                XCTFail(); return CacheResponse(status: 8)
            }, refreshSystem: { count += 1; return outcome })
            let sheet = MemoryConfirmation(plan: .systemCache, cleaner: cleaner) { _ in XCTFail() }
            XCTAssertLessThan(NSHostingView(rootView: sheet).fittingSize.height, 480)
            XCTAssertEqual(count,0)
            await cleaner.perform(.systemCache)
            XCTAssertEqual(count,1)
            XCTAssertEqual(cleaner.report?.summary,outcome.title)
            XCTAssertNil(cleaner.report?.releasedBytes)
            XCTAssertFalse(cleaner.busy)
        }
        XCTAssertEqual(SystemCacheResult.parse("completed\n",exited:true),.completed)
        XCTAssertEqual(SystemCacheResult.parse("-128",exited:true),.cancelled)
        XCTAssertEqual(SystemCacheResult.parse("completed",exited:false),.failed(nil))
        XCTAssertEqual(SystemCacheResult.parse("0",exited:true),.failed(0))
        XCTAssertEqual(SystemCacheResult.parse("8",exited:true),.failed(8))
        XCTAssertTrue(SystemCacheEngine.source.contains(#"do shell script "/usr/sbin/purge" with administrator privileges"#))
        XCTAssertEqual(SystemCacheEngine.source.components(separatedBy: "do shell script").count, 2)
    }
}
