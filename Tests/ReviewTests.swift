import SwiftUI
import XCTest

@testable import Qifu

final class ReviewTests: XCTestCase {
    private let base = Date(timeIntervalSinceReferenceDate: 50000)
    private func row(
        _ time: Double, _ cpu: Double? = 35, restart: Bool = false, battery: Double = 85, thermal: String = "正常",
        pressure: String = "正常"
    ) -> MachineSample {
        var power = PowerReading()
        power.systemWatts = 20
        return MachineSample(
            date: base.addingTimeInterval(time), cpu: cpu, systemCPU: 8, memoryGB: 14,
            totalGB: 24, pressure: pressure, downMB: 3, upMB: 0.5, networkName: "test", battery: battery,
            powerWatts: nil,
            powerState: "外接电源", availableDiskGB: 110, thermal: thermal, powerDetails: power, beginsSampling: restart
        )
    }
    func testGapResetsDetectionTrimmingAndCumulativeTotals() throws {
        let data = [
            row(0, 95), row(3, 85), row(6, 85), row(9, 85), row(10, 91), row(16, 92, restart: true), row(36, 86),
            row(38, 94),
        ]
        let clip = try XCTUnwrap(
            ReviewClip(history: data, from: base, to: base.addingTimeInterval(40), title: "构建"))
        XCTAssertTrue(clip.partial)
        XCTAssertEqual(clip.markers.map(\.signal), [.busy])
        XCTAssertEqual(clip.gaps, 2)
        XCTAssertEqual(clip.closest(-1), 0)
        XCTAssertEqual(clip.closest(1.1), 7)
        XCTAssertEqual(clip.closest(25 / 38.0), 5)
        XCTAssertEqual(clip.peak(.cpu), 0)
        XCTAssertNil(clip.peak(.gpu))
        let record = try XCTUnwrap(clip.summary(1...7))
        XCTAssertEqual(record.start, data[1].date)
        XCTAssertEqual(record.finish, data[7].date)
        XCTAssertEqual(record.label, "构建")
        XCTAssertEqual(record.cpu, 94)
        XCTAssertEqual(record.samples, 7)
        XCTAssertEqual(record.systemEnergy?.seconds, 9)
        XCTAssertEqual(record.metrics?.downloaded.total, 27)
        XCTAssertEqual(record.metrics?.uploaded.total, 4.5)
        XCTAssertNil(clip.summary(4...5))
        XCTAssertNil(clip.summary(5...6))
        XCTAssertNil(clip.summary(0...0))
        XCTAssertNil(clip.summary(0...99))
    }

    func testFiltersOutOfWindowAndDuplicateDates() throws {
        let data = [row(1), row(1), row(0), row(2), row(5, nil)]
        XCTAssertNil(ReviewClip(history: data, from: base, to: base.addingTimeInterval(1), title: ""))
        let clip = try XCTUnwrap(
            ReviewClip(history: data, from: base.addingTimeInterval(1), to: base.addingTimeInterval(20), title: ""))
        XCTAssertEqual(clip.samples.count, 3)
        XCTAssertTrue(clip.partial)
        XCTAssertEqual(clip.closest(0.25), 1)
    }

    func testTriggerUsesElapsedTimeHysteresisAndPriority() {
        var tracker = SignalTracker()
        for t in [0.0, 2, 4, 6] { tracker.accept(row(t, 80)) }
        XCTAssertNil(tracker.current)
        tracker.accept(row(8, 81))
        XCTAssertEqual(tracker.current, .busy)
        tracker.accept(row(10, 71))
        XCTAssertEqual(tracker.current, .busy)
        tracker.accept(row(12, 69))
        XCTAssertNil(tracker.current)
        var s = row(14, battery: 10)
        tracker.accept(s)
        XCTAssertNil(tracker.current)
        s.powerDetails.onBattery = true
        tracker.accept(s)
        XCTAssertEqual(tracker.current, .low)
        s = row(15, thermal: "较热")
        tracker.accept(s)
        XCTAssertEqual(tracker.current, .hot)
        XCTAssertEqual(tracker.current?.metric(for: s), .cpu)
        s.sensors.cpu = [60]
        XCTAssertEqual(tracker.current?.metric(for: s), .temperature)
        s = row(16, thermal: "较热", pressure: "警告")
        tracker.accept(s)
        XCTAssertEqual(tracker.current, .pressure)
        tracker.accept(row(30, 98))
        XCTAssertNil(tracker.current)
    }

    func testHintsExcludeOtherUsersAndNeverEnterSummaries() throws {
        func process(_ cpu: Double?, uid: uid_t = getuid()) -> RunningTask {
            RunningTask(
                id: RunningID(pid: 123, start: timeval()), parent: 0, uid: uid, name: "PreviewProcessOnly",
                cpu: cpu, resident: nil, threads: nil, app: nil, tool: nil)
        }
        let hint = LoadHint.busiest(
            in: [process(900, uid: getuid() + 1), process(nil), process(50), process(110)], at: base)
        XCTAssertEqual(hint?.cpu, 110)
        var first = row(0)
        first.loadHint = hint
        let clip = try XCTUnwrap(
            ReviewClip(history: [first, row(2)], from: base, to: base.addingTimeInterval(2), title: "回看"))
        let data = try JSONEncoder().encode(XCTUnwrap(clip.summary(0...1)))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("PreviewProcessOnly"))
    }

    @MainActor func testBoundedSnapshotAndReturningToDashboard() throws {
        let model = Monitor()
        defer { model.fans.shutdown() }
        let data = [row(0), row(1), row(3)]
        let clip = try XCTUnwrap(ReviewClip(history: data, from: base, to: base.addingTimeInterval(3), title: "回看"))
        model.compareRecords()
        model.present(clip)
        model.accept(row(4))
        XCTAssertEqual(model.clip?.samples.count, 3)
        let host = NSHostingView(rootView: Dashboard(model: model))
        host.frame = .init(x: 0, y: 0, width: mainWidth, height: mainHeight)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.fittingSize, host.frame.size)
        model.dismissInspection()
        XCTAssertTrue(model.comparing)
        model.dismissInspection()
        XCTAssertFalse(model.inspecting)
        model.present(clip)
        model.select(.hardware)
        XCTAssertFalse(model.inspecting)
    }

    func testPairUsesEqualCountsWithoutIncludingThePivotTwice() throws {
        let data = (0...300).map { row(Double($0), $0 < 120 ? 10 : 50) }
        let clip = try XCTUnwrap(
            ReviewClip(history: data, from: base, to: base.addingTimeInterval(300), title: "测试"))
        let pair = try XCTUnwrap(clip.comparison(at: 120, in: 0...300))
        XCTAssertEqual(pair.count, 2)
        XCTAssertEqual(pair[0].samples, 60)
        XCTAssertEqual(pair[1].samples, 60)
        XCTAssertEqual(pair[1].finish, data[119].date)
        XCTAssertEqual(pair[0].start, data[120].date)
        XCTAssertEqual(pair[1].cpu, 10)
        XCTAssertEqual(pair[0].cpu, 50)
        XCTAssertNil(clip.comparison(at: 0, in: 0...300))
        XCTAssertNil(clip.comparison(at: 120, in: 130...200))
        XCTAssertEqual(clip.pairedCount(at: 120, in: 114...200), 6)
        XCTAssertNil(clip.comparison(at: 299, in: 100...299))
    }
    func testPairNeverCrossesNewSession() throws {
        let data = [row(0), row(1), row(2), row(3, restart: true), row(4), row(5), row(6)]
        let clip = try XCTUnwrap(ReviewClip(history: data, from: base, to: base.addingTimeInterval(6), title: "测试"))
        XCTAssertNil(clip.comparison(at: 3, in: 0...6))
        XCTAssertNil(clip.comparison(at: 4, in: 0...6))
        XCTAssertEqual(clip.pairedCount(at: 5, in: 0...6), 2)
    }
    @MainActor func testSummaryNamingAndPrivacy() throws {
        let suite = "Qifu.PulseTests." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let r = Recorder(defaults: prefs)
        let clip = try XCTUnwrap(
            ReviewClip(history: [row(0), row(1)], from: base, to: base.addingTimeInterval(1), title: "测试"))
        let entry = try XCTUnwrap(clip.summary(0...1))
        XCTAssertTrue(r.saveRetrospective(entry))
        r.rename(entry.id, to: "  首次\n归档  ")
        XCTAssertEqual(Recorder(defaults: prefs).recent.first?.label, "首次 归档")
        r.rename(entry.id, to: String(repeating: "测", count: 70))
        XCTAssertEqual(r.recent.first?.label?.count, 40)
        r.rename(entry.id, to: "  ")
        XCTAssertNil(Recorder(defaults: prefs).recent.first?.label)
    }
}
