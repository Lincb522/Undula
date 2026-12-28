import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Qifu

final class GlobalHotKeyTests: XCTestCase {
    private let flags: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    @MainActor
    private func bind(_ keys: GlobalHotKeys, id: Int, code: Int, reused: Bool = false) throws -> EventHotKeyID {
        let status = keys.register(id: id, code: UInt32(code), modifiers: flags)
        try XCTSkipIf(!reused && status == eventHotKeyExistsErr, "Test shortcut is already in use")
        XCTAssertEqual(status, noErr)
        return try XCTUnwrap(keys.identifier(for: id))
    }

    // Send directly to this process. No keystrokes are posted to the system.
    @MainActor
    private func send(_ id: EventHotKeyID, pressed: Bool) throws {
        let kind = pressed ? kEventHotKeyPressed : kEventHotKeyReleased
        var created: EventRef?
        XCTAssertEqual(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kind),
                                   GetCurrentEventTime(), 0, &created), noErr)
        let event = try XCTUnwrap(created)
        defer { ReleaseEvent(event) }
        var key = id
        XCTAssertEqual(SetEventParameter(event, EventParamName(kEventParamDirectObject),
                                         EventParamType(typeEventHotKeyID),
                                         MemoryLayout<EventHotKeyID>.size, &key), noErr)
        SendEventToEventTarget(event, GetApplicationEventTarget())
    }

    @MainActor func testHoldDoesNotRepeatAndRebindingIgnoresStaleEvents() throws {
        var presses: [Int] = []
        let keys = GlobalHotKeys { presses.append($0) }
        defer { keys.shutdown() }
        let first = try bind(keys, id: 1, code: kVK_F17)
        try send(first, pressed: true)
        XCTAssertEqual(keys.register(id: 1, code: UInt32(kVK_F17), modifiers: flags.union(.capsLock)), noErr)
        try send(first, pressed: true)
        XCTAssertEqual(presses, [1])
        try send(first, pressed: false)
        try send(first, pressed: true)
        XCTAssertEqual(presses, [1, 1])
        let second = try bind(keys, id: 1, code: kVK_F18)
        try send(first, pressed: false)
        try send(first, pressed: true)
        try send(EventHotKeyID(signature: 0, id: second.id), pressed: true)
        XCTAssertEqual(presses, [1, 1])
        try send(second, pressed: true)
        XCTAssertEqual(presses, [1, 1, 1])
    }

    @MainActor func testConflictingChangeKeepsOriginalHotKeyAndReleasesOnShutdown() throws {
        var presses: [Int] = []
        let keys = GlobalHotKeys { presses.append($0) }
        defer { keys.shutdown() }
        let original = try bind(keys, id: 1, code: kVK_F19)
        let occupied = try bind(keys, id: 2, code: kVK_F20)
        XCTAssertEqual(keys.register(id: 1, code: UInt32(kVK_F20), modifiers: flags),
                       OSStatus(eventHotKeyExistsErr))
        try send(original, pressed: true)
        try send(occupied, pressed: true)
        XCTAssertEqual(presses, [1, 2])
        keys.unregister(id: 2)
        keys.unregister(id: 2)
        let replacement = try bind(keys, id: 1, code: kVK_F20, reused: true)
        keys.shutdown()
        keys.shutdown()
        try send(replacement, pressed: true)
        XCTAssertEqual(presses, [1, 2])
        let new = try bind(keys, id: 3, code: kVK_F20, reused: true)
        try send(new, pressed: true)
        XCTAssertEqual(presses, [1, 2, 3])
    }

    @MainActor func testAnotherOwnerCannotReplaceShortcutAndDeinitFreesIt() throws {
        var presses: [Int] = []
        let keys = GlobalHotKeys { presses.append($0) }
        defer { keys.shutdown() }
        let original = try bind(keys, id: 1, code: kVK_F15)
        do {
            let other = GlobalHotKeys { _ in XCTFail("Event routed to wrong owner") }
            _ = try bind(other, id: 1, code: kVK_F16)
            try withExtendedLifetime(other) {
                XCTAssertEqual(keys.register(id: 1, code: UInt32(kVK_F16), modifiers: flags),
                               OSStatus(eventHotKeyExistsErr))
                try send(original, pressed: true)
                XCTAssertEqual(presses, [1])
            }
        }
        let replacement = try bind(keys, id: 1, code: kVK_F16, reused: true)
        try send(replacement, pressed: true)
        XCTAssertEqual(presses, [1, 1])
    }
}

extension GlobalHotKeyTests {
    // Exercise the native window lifecycle in the isolated host. Reserve rare
    // test chords so this can also run while the installed app has the defaults.
    @MainActor func testReturningFromBackgroundViaHotKeyReusesDashboard() throws {
        let name = "Undula.QuickIntegration." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let controller = ApplicationController()
        let window = PlateWindow(contentRect: .init(x: 0, y: 0, width: 100, height: 80),
                                 styleMask: [.borderless, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        controller.dashboard = window
        let store = ShortcutStore(defaults)
        let policy = NSApp.activationPolicy()
        defer {
            store.shutdown()
            controller.model.fans.shutdown()
            window.orderOut(nil)
            NSApp.setActivationPolicy(policy)
        }
        let driver = GlobalHotKeys { [weak controller, weak store] id in
            if let action = store?.registeredAction(id) { controller?.performQuickAction(action) }
        }
        XCTAssertNil(store.set(KeyChord(code: UInt32(kVK_F14), modifiers: flags), for: .tasks))
        XCTAssertNil(store.set(KeyChord(code: UInt32(kVK_F13), modifiers: flags), for: .palette))
        store.activate(driver)
        try XCTSkipIf(store.issue(for: .tasks) != nil || store.issue(for: .palette) != nil,
                      "Test shortcut is already in use")
        let taskKey = try XCTUnwrap(driver.identifier(for: QuickAction.tasks.registrationID))
        let menuKey = try XCTUnwrap(driver.identifier(for: QuickAction.palette.registrationID))
        controller.model.settings(.shortcuts)
        window.orderFront(nil)
        controller.performQuickAction(.background)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(NSApp.activationPolicy(), .accessory)
        try send(menuKey, pressed: true)
        try send(menuKey, pressed: false)
        XCTAssertFalse(window.isVisible)
        let quick = try XCTUnwrap(NSApp.windows.first { $0.title == "Undula 快捷操作" && $0.isVisible })
        try send(taskKey, pressed: true)
        try send(taskKey, pressed: false)
        XCTAssertFalse(quick.isVisible)
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(controller.dashboard === window)
        XCTAssertTrue(controller.model.canZoomTasks)
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
        controller.model.showDestination(.overview)
        controller.performQuickAction(.background)
        try send(taskKey, pressed: true)
        try send(taskKey, pressed: false)
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(controller.model.canZoomTasks)
    }
}
