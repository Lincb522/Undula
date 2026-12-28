import AppKit
import SwiftUI
import XCTest
@testable import Qifu

final class StatusWindowTests: XCTestCase {
    @MainActor func testFlyoutIsOnTheScreenHoldingTheButton() {
        for visible in [CGRect(x: 0, y: 76, width: 1440, height: 820), CGRect(x: -1728, y: -110, width: 1728, height: 900)] {
            for x in [visible.minX, visible.midX, visible.maxX - 18] {
                let anchor = CGRect(x: x, y: visible.maxY, width: 18, height: 27)
                let rect = StatusPlacement.frame(anchor: anchor, visible: visible, size: StatusFlyout.size)
                XCTAssertTrue(visible.contains(rect))
                XCTAssertLessThan(rect.maxY, anchor.minY)
                XCTAssertEqual(rect.size, StatusFlyout.size)
            }
        }
    }

    @MainActor func testFittingAndDismissAreIndependentOfDashboard() {
        let model = Monitor()
        defer { model.fans.shutdown() }
        let frame = CGRect(origin: .zero, size: StatusFlyout.size)
        let view = NSHostingView(rootView: StatusFlyout(model: model, perform: { _ in }))
        view.frame = frame
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.fittingSize, frame.size)
        let panel = StatusWindow(frame: frame, model: model, perform: { _ in })
        var count = 0
        panel.dismissed = { count += 1 }
        panel.cancelOperation(nil)
        panel.dismiss()
        XCTAssertEqual(count, 1)
        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(model.showOptions)
    }

    func testFlyoutAloneWakesSamplingAndRestoresIdle() {
        var policy = SamplingPolicy(dashboardOpen: false, exposed: false, panelShown: false, expanded: false,
                                    recording: false, interval: 2)
        XCTAssertNil(policy.cadence)
        policy.statusOpen = true
        XCTAssertEqual(policy.cadence, 2)
        policy.statusOpen = false
        XCTAssertNil(policy.cadence)
        policy = SamplingPolicy(dashboardOpen: false, exposed: false, panelShown: false, expanded: false,
                                recording: true, interval: 5, statusOpen: true)
        XCTAssertEqual(policy.cadence, 1)
    }
}

extension StatusWindowTests {
    private func row(_ time: TimeInterval, _ percent: Double?, restart: Bool = false) -> MachineSample {
        MachineSample(date: Date(timeIntervalSince1970: time), cpu: percent, systemCPU: nil, memoryGB: 12,
                      totalGB: 24, pressure: "正常", downMB: nil, upMB: nil, networkName: "test", battery: 84,
                      powerWatts: nil, powerState: "电池", availableDiskGB: 100, thermal: "正常", beginsSampling: restart)
    }
    func testTemplateLevelsFollowSamplesAndDropStaleHistory() {
        let history = [row(0, 9), row(1, 0), row(2, 50), row(3, 100)]
        XCTAssertEqual(TrayGlyph(.beat, history: history).levels, [0, 8, 16])
        XCTAssertEqual(TrayGlyph(.rings, history: history).levels, [40, 12])
        XCTAssertEqual(TrayGlyph(.logo, history: history), TrayGlyph(.logo, history: []))
        XCTAssertEqual(TrayGlyph(.beat, history: history + [row(14, 25)]).levels, [nil, nil, 4])
        let reset = TrayGlyph(.trend, history: history + [row(4, 75, restart: true)])
        XCTAssertEqual(reset.levels.count, 12)
        XCTAssertEqual(reset.levels.compactMap { $0 }, [24])
        XCTAssertEqual(TrayGlyph(.beat, history: [row(1, .nan), row(2, -1), row(3, .infinity)]).levels, [nil, 0, nil])
        XCTAssertEqual(TrayGlyph(.beat, history: [row(0, 10)]), TrayGlyph(.beat, history: [row(0, 10.03)]))
    }

    @MainActor func testTextAndGlyphAreIndependentAndPersist() {
        let name = "Undula.TrayTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let tray = MenuReadouts(defaults: defaults)
        XCTAssertEqual(tray.style, .beat)
        XCTAssertTrue(tray.requiresSampling)
        XCTAssertEqual(tray.title(sample: nil, usage: nil), "")
        var updates = 0
        tray.changed = { updates += 1 }
        tray.style = .logo
        XCTAssertFalse(tray.requiresSampling)
        tray.toggle(.ram)
        XCTAssertTrue(tray.requiresSampling)
        tray.style = .rings
        XCTAssertEqual(updates, 3)
        let copy = MenuReadouts(defaults: defaults)
        XCTAssertEqual(copy.style, .rings)
        XCTAssertEqual(copy.chosen, [.ram])
    }

    @MainActor func testEveryTrayIconFitsNativeButtonAndRendersAtRest() throws {
        for style in TrayStyle.allCases {
            for history in [[], [row(0, 20), row(1, 55), row(2, 100)]] {
                let image = TrayGlyph(style, history: history).image()
                XCTAssertTrue(image.isTemplate)
                XCTAssertEqual(image.size, CGSize(width: 20, height: 18))
                let data = try XCTUnwrap(image.tiffRepresentation)
                let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
                let pixels = (0..<bitmap.pixelsWide).reduce(0) { n, x in
                    n + (0..<bitmap.pixelsHigh).filter { y in
                        (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.01
                    }.count
                }
                XCTAssertGreaterThan(pixels, 0)
                XCTAssertLessThan(pixels, bitmap.pixelsWide * bitmap.pixelsHigh)
            }
        }
    }
}
