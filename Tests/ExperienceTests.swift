import AppKit
import SwiftUI
import XCTest
@testable import Qifu

final class ExperienceTests: XCTestCase {
    @MainActor func testDirectTransitionsBetweenInsightsSettingsGuideAndPages() {
        isolated { prefs, _ in
            let model = Monitor(preferences: prefs)
            defer { model.fans.shutdown() }
            model.openInsights()
            XCTAssertTrue(model.showInsights)
            model.settings(.permissions)
            XCTAssertTrue(model.showOptions)
            XCTAssertFalse(model.showInsights || model.showingContent)
            XCTAssertEqual(model.preferencePane, .permissions)
            model.settings(.developer)
            XCTAssertTrue(model.showOptions)
            model.replayGuide()
            XCTAssertTrue(model.guideVisible)
            model.finishGuide()
            XCTAssertTrue(model.showOptions)
            model.openInsights()
            XCTAssertTrue(model.showInsights)
            model.select(.cleanup)
            XCTAssertTrue(model.showingContent)
            XCTAssertEqual(model.feature, .cleanup)
        }
    }

    @MainActor private func isolated(_ run: (ExperiencePreferences, UserDefaults) throws -> Void) rethrows {
        let name = "Undula.PresentationTests." + UUID().uuidString
        let store = UserDefaults(suiteName: name)!
        defer { store.removePersistentDomain(forName: name) }
        try run(ExperiencePreferences(store), store)
    }

    #if DEBUG
    @MainActor func testDockReopenDoesNotOpenWindowInsideTestHost() {
        let controller = ApplicationController()
        defer { controller.model.fans.shutdown() }
        XCTAssertFalse(controller.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
        XCTAssertNil(controller.dashboard)
    }
    #endif

    @MainActor func testOnlyFirstRunShowsGuideAndReplayReturnsToSettings() {
        isolated { prefs, store in
            let model = Monitor(preferences: prefs)
            defer { model.fans.shutdown() }
            prefs.launchMotion = false
            model.beginExperience()
            XCTAssertTrue(model.guideVisible)
            XCTAssertNil(model.signatureID)
            model.finishGuide()
            XCTAssertFalse(model.guideVisible)
            XCTAssertTrue(ExperiencePreferences(store).guideSeen)
            model.beginExperience()
            XCTAssertFalse(model.guideVisible)
            model.settings(.general)
            model.replayGuide()
            XCTAssertTrue(model.guideVisible)
            XCTAssertFalse(model.showOptions)
            model.finishGuide()
            XCTAssertTrue(model.showOptions)
            model.select(.overview)
            XCTAssertTrue(model.showingContent)
        }
    }

    @MainActor func testLaunchPreferencesPersistAndCorruptDurationsFallBack() {
        isolated { prefs, store in
            XCTAssertTrue(prefs.launchMotion)
            XCTAssertTrue(prefs.alwaysOnTop)
            XCTAssertEqual(prefs.recordMinutes, 15)
            prefs.launchMotion = false
            prefs.historyMinutes = 5
            prefs.recordMinutes = 30
            prefs.hoverDelay = 70
            prefs.closeDelay = 800
            prefs.background = 4
            prefs.alwaysOnTop = false
            prefs.taskTree = false
            prefs.compactTasks = true
            prefs.startPage = .power
            let next = ExperiencePreferences(store)
            XCTAssertEqual(next.historyMinutes, 5)
            XCTAssertEqual(next.recordMinutes, 30)
            XCTAssertEqual(next.background, 4)
            XCTAssertEqual(next.hoverDelay, 70)
            XCTAssertEqual(next.closeDelay, 800)
            XCTAssertFalse(next.launchMotion)
            XCTAssertFalse(next.alwaysOnTop)
            XCTAssertFalse(next.taskTree)
            XCTAssertTrue(next.compactTasks)
            let model = Monitor(preferences: next)
            defer { model.fans.shutdown() }
            model.beginExperience()
            XCTAssertEqual(model.span, 300)
            XCTAssertEqual(model.feature, .power)
            store.set(90, forKey: "session.minutes")
            store.set(-1, forKey: "notch.openDelay")
            store.set(999, forKey: "startup.feature")
            let safe = ExperiencePreferences(store)
            XCTAssertEqual(safe.recordMinutes, 15)
            XCTAssertEqual(safe.hoverDelay, 165)
            XCTAssertEqual(safe.startPage, .overview)
        }
    }

    @MainActor func testWindowReturnsFromExpansionAndRejectsZoomDuringComparison() {
        isolated { prefs, _ in
            let model = Monitor(preferences: prefs)
            defer { model.fans.shutdown() }
            var changes = [Bool]()
            model.resizeDashboard = { wide in
                changes.append(wide)
                return wide ? CGSize(width: 1200, height: 760) : WorkspaceWindow.normal
            }
            model.toggleWorkspaceWide()
            XCTAssertTrue(changes.isEmpty)
            model.select(.tasks)
            model.toggleWorkspaceWide()
            XCTAssertEqual(model.canvasSize.width, 1200)
            model.settings(.tasks)
            XCTAssertFalse(model.workspaceWide)
            XCTAssertEqual(model.canvasSize, WorkspaceWindow.normal)
            prefs.taskFocus = true
            model.closeSettings()
            XCTAssertTrue(model.workspaceWide)
            model.select(.overview)
            XCTAssertEqual(changes, [true, false, true, false])
            model.select(.tasks)
            model.compareRecords()
            model.toggleWorkspaceWide()
            XCTAssertFalse(model.workspaceWide)
            XCTAssertEqual(model.canvasSize, WorkspaceWindow.normal)
        }
    }

    @MainActor func testCleanupZoomIsIndependentFromTaskFocusAndKeepsSelections() {
        isolated { prefs, _ in
            prefs.taskFocus = true
            let model = Monitor(preferences: prefs)
            defer { model.fans.shutdown() }
            var resizeCalls = [Bool]()
            let expanded = CGSize(width: 1240, height: 785)
            model.resizeDashboard = {
                resizeCalls.append($0)
                return $0 ? expanded : WorkspaceWindow.normal
            }
            model.select(.cleanup)
            XCTAssertTrue(model.canZoomWorkspace)
            XCTAssertFalse(model.canZoomTasks)
            XCTAssertFalse(model.workspaceWide)
            model.cleanupMode = .disk
            model.cleanup.filter = .logs
            model.cleanup.selected = ["fixture.log"]
            model.cleanup.scanned = true
            model.toggleWorkspaceWide()
            XCTAssertEqual(model.canvasSize, expanded)
            model.select(.cleanup)
            model.cleanupMode = .mole
            model.openMemoryCleanup()
            XCTAssertTrue(model.workspaceWide)
            model.toggleWorkspaceWide()
            XCTAssertEqual(model.canvasSize, WorkspaceWindow.normal)
            XCTAssertEqual(resizeCalls, [true, false])
            XCTAssertEqual(model.cleanup.filter, .logs)
            XCTAssertEqual(model.cleanup.selected, ["fixture.log"])
            XCTAssertTrue(model.cleanup.scanned)
            model.toggleWorkspaceWide()
            model.settings()
            model.toggleWorkspaceWide()
            XCTAssertEqual(model.canvasSize, WorkspaceWindow.normal)
            model.closeSettings()
            XCTAssertFalse(model.workspaceWide)
            model.toggleWorkspaceWide()
            model.select(.tasks)
            XCTAssertTrue(model.canZoomTasks && model.workspaceWide)
            model.select(.cleanup)
            XCTAssertFalse(model.workspaceWide)
            model.toggleWorkspaceWide()
            model.openSnapshots()
            XCTAssertFalse(model.canZoomWorkspace)
            XCTAssertEqual(model.canvasSize, WorkspaceWindow.normal)
        }
    }

    func testFrameFitsDifferentDisplays() {
        for display in [CGRect(x: -1920, y: 85, width: 1920, height: 1000),
                        CGRect(x: 0, y: 70, width: 1280, height: 670),
                        CGRect(x: 40, y: 52, width: 916, height: 606)] {
            let old = CGRect(origin: CGPoint(x: display.maxX - 920, y: display.minY + 13), size: WorkspaceWindow.normal)
            for wide in [false, true] {
                let frame = WorkspaceWindow.frame(around: old, in: display, expanded: wide)
                XCTAssertTrue(display.contains(frame))
                XCTAssertGreaterThanOrEqual(frame.width, mainWidth)
                XCTAssertGreaterThanOrEqual(frame.height, mainHeight)
                if !wide { XCTAssertEqual(frame.size, WorkspaceWindow.normal) }
            }
        }
    }

    func testSamplingCadenceHonorsBackgroundFloorAndRecordPriority() {
        func cadence(_ expanded: Bool, _ recording: Bool) -> Int? {
            SamplingPolicy(dashboardOpen: false, exposed: false, panelShown: true, expanded: expanded,
                           recording: recording, interval: 2, background: 5).cadence
        }
        XCTAssertEqual(cadence(false, false), 5)
        XCTAssertEqual(cadence(true, false), 2)
        XCTAssertEqual(cadence(true, true), 1)
    }

    @MainActor func testGuideSettingsAndWideTaskWindowFit() {
        isolated { prefs, _ in
            let model = Monitor(preferences: prefs)
            model.windowVisible = false
            defer { model.fans.shutdown() }
            @MainActor func check() {
                let host = NSHostingView(rootView: Dashboard(model: model))
                host.frame = CGRect(origin: .zero, size: model.canvasSize)
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(host.fittingSize, model.canvasSize)
            }
            model.presentation = .guide
            check()
            for pane in PreferencePane.allCases {
                model.settings(pane)
                check()
            }
            model.resizeDashboard = { $0 ? CGSize(width: 1300, height: 850) : WorkspaceWindow.normal }
            model.select(.tasks)
            model.toggleWorkspaceWide()
            check()
        }
    }
}

extension ExperienceTests {
    @MainActor func testOverviewCursorKeepsTimeWhileHistoryMovesAndSkipsGaps() {
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        func item(_ time: TimeInterval) -> MachineSample {
            MachineSample(date: start.addingTimeInterval(time), cpu: time, systemCPU: nil, memoryGB: time,
                          totalGB: 24, pressure: "正常", downMB: time, upMB: 0, networkName: "test", battery: 80,
                          powerWatts: nil, powerState: "电池", availableDiskGB: 400, thermal: "正常")
        }
        let cursor = OverviewCursor()
        cursor.move(0, history: [item(1)], seconds: 60)
        XCTAssertNil(cursor.sample)
        let history = [item(0), item(10), item(12), item(66), item(70)]
        cursor.move(0, history: history, seconds: 60)
        XCTAssertEqual(cursor.sample?.cpu, 10)
        cursor.move(0.18, history: history, seconds: 60)
        XCTAssertEqual(cursor.sample?.cpu, 12)
        XCTAssertEqual(cursor.sample?.memoryGB, 12)
        XCTAssertEqual(cursor.sample?.downMB, 12)
        let later = [item(65), item(70), item(90)]
        cursor.move(1.5, history: later, seconds: 60)
        XCTAssertEqual(cursor.sample?.cpu, 70)
        cursor.release()
        XCTAssertNil(cursor.sample)
        XCTAssertNil(cursor.clip)
        cursor.move(1, history: later, seconds: 60)
        XCTAssertEqual(cursor.sample?.cpu, 90)
    }
}
