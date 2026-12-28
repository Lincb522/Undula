import AppKit
import SwiftUI
import XCTest
@testable import Qifu

final class CloseBehaviorTests: XCTestCase {
    @MainActor func testAskIsDefaultAndTemporaryChoicesDoNotSetDefaults() throws {
        let name = "Undula.Close." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let prefs = ExperiencePreferences(store)
        XCTAssertEqual(prefs.closeBehavior, .ask)
        for choice in [CloseBehavior.background, .quit] {
            prefs.rememberClose(choice, remember: false)
            XCTAssertEqual(ExperiencePreferences(store).closeBehavior, .ask)
            prefs.rememberClose(choice, remember: true)
            XCTAssertEqual(ExperiencePreferences(store).closeBehavior, choice)
            prefs.closeBehavior = .ask
            XCTAssertEqual(ExperiencePreferences(store).closeBehavior, .ask)
        }
        store.set("unsupported", forKey: "window.closeBehavior")
        XCTAssertEqual(ExperiencePreferences(store).closeBehavior, .ask)
    }

    func testExplicitBackgroundModeMaintainsSamplingOnlyWhileResident() {
        var policy = SamplingPolicy(dashboardOpen: false, exposed: false, panelShown: false, expanded: false,
                                    recording: false, interval: 2, background: 5)
        XCTAssertNil(policy.cadence)
        policy.backgroundResident = true
        XCTAssertEqual(policy.cadence, 5)
        policy.statusOpen = true
        XCTAssertEqual(policy.cadence, 2)
        policy.statusOpen = false
        XCTAssertEqual(policy.cadence, 5)
        policy.backgroundResident = false
        XCTAssertNil(policy.cadence)
        XCTAssertEqual(SamplingPolicy(dashboardOpen: false, exposed: false, panelShown: false, expanded: false,
                       recording: true, interval: 5, backgroundResident: true).cadence, 1)
    }

    @MainActor func testPromptAndSettingsFitAndDoNotActivateTools() {
        let model = Monitor()
        defer { model.fans.shutdown() }
        let panel = ClosePanel(model: model)
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertEqual(panel.contentView?.frame.size, ClosePanel.size)
        XCTAssertNil(panel.decision)
        let view = NSHostingView(rootView: CloseChoices(model: model) { _, _ in XCTFail("Unexpected selection") })
        XCTAssertEqual(view.fittingSize, ClosePanel.size)
        XCTAssertFalse(model.toolBusy)
        XCTAssertNil(model.start)
        let controller = ApplicationController()
        defer { controller.model.fans.shutdown() }
        XCTAssertFalse(controller.applicationShouldTerminateAfterLastWindowClosed(NSApp))
    }
}

@MainActor private final class InterceptClose: NSObject, NSWindowDelegate {
    var requests = 0
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        requests += 1
        return false
    }
}

extension CloseBehaviorTests {
    @MainActor func testRedButtonAndCloseCommandReachTheBorderlessWindowDelegate() throws {
        let window = PlateWindow(contentRect: .init(x: 0, y: 0, width: 200, height: 80),
                                 styleMask: [.borderless, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let spy = InterceptClose()
        window.delegate = spy
        window.performClose(nil)
        XCTAssertEqual(spy.requests, 1)
        let host = NSHostingView(rootView: WindowControls())
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func firstButton(_ view: NSView) -> NSButton? {
            if let button = view as? NSButton { return button }
            return view.subviews.compactMap(firstButton).first
        }
        let button = try XCTUnwrap(firstButton(host))
        XCTAssertTrue(button.isEnabled)
        XCTAssertTrue(button.sendAction(button.action, to: button.target))
        XCTAssertEqual(spy.requests, 2)
    }
}
