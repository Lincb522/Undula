import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Qifu

final class ShortcutTests: XCTestCase {
    @MainActor private final class Registry: HotKeyRegistering {
        var keys: [Int: KeyChord] = [:]
        var unavailable: KeyChord?
        func register(id: Int, code: UInt32, modifiers: NSEvent.ModifierFlags) -> OSStatus {
            let next = KeyChord(code: code, modifiers: modifiers)
            if unavailable == next { return OSStatus(eventHotKeyExistsErr) }
            keys[id] = next
            return noErr
        }
        func unregister(id: Int) { keys.removeValue(forKey: id) }
        func shutdown() { keys.removeAll() }
    }

    @MainActor private func isolated(_ run: (ShortcutStore, UserDefaults) throws -> Void) rethrows {
        let name = "Undula.ShortcutTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try run(ShortcutStore(defaults), defaults)
    }

    @MainActor func testTaskAndPaletteDefaultsAndPersistentOptOut() {
        isolated { store, defaults in
            let driver = Registry()
            store.activate(driver)
            XCTAssertEqual(driver.keys.count, 2)
            XCTAssertEqual(store.binding(for: .tasks)?.display, "⌃⇧Esc")
            XCTAssertEqual(store.binding(for: .palette)?.display, "⌃⇧空格")
            XCTAssertEqual(store.registeredAction(QuickAction.tasks.registrationID), .tasks)
            XCTAssertNil(store.set(nil, for: .tasks))
            XCTAssertNil(store.set(nil, for: .palette))
            XCTAssertTrue(driver.keys.isEmpty)
            let next = ShortcutStore(defaults)
            XCTAssertNil(next.binding(for: .tasks))
            XCTAssertNil(next.binding(for: .palette))
            next.restoreDefaults()
            XCTAssertEqual(ShortcutStore(defaults).binding(for: .tasks)?.display, "⌃⇧Esc")
        }
    }

    @MainActor func testConflictsKeepOriginalAndRecordingTemporarilyReleasesAllKeys() throws {
        try isolated { store, defaults in
            let driver = Registry()
            store.activate(driver)
            let old = driver.keys
            let new = try XCTUnwrap(KeyChord(code: 17, modifiers: [.control, .option, .capsLock]))
            XCTAssertEqual(new.display, "⌃⌥T")
            driver.unavailable = new
            XCTAssertNotNil(store.set(new, for: .tasks))
            XCTAssertEqual(driver.keys, old)
            store.startRecording(.tasks)
            XCTAssertTrue(driver.keys.isEmpty)
            XCTAssertNil(store.registeredAction(QuickAction.tasks.registrationID))
            XCTAssertNotNil(store.set(store.binding(for: .palette), for: .tasks))
            XCTAssertNotNil(store.set(new, for: .tasks))
            XCTAssertEqual(store.recording, .tasks)
            store.stopRecording()
            XCTAssertEqual(driver.keys, old)
            driver.unavailable = nil
            store.startRecording(.tasks)
            XCTAssertNil(store.set(new, for: .tasks))
            XCTAssertNil(store.recording)
            XCTAssertEqual(driver.keys.count, 2)
            XCTAssertEqual(driver.keys[QuickAction.tasks.registrationID], new)
            XCTAssertEqual(ShortcutStore(defaults).binding(for: .tasks), new)
            store.shutdown()
            XCTAssertTrue(driver.keys.isEmpty)
            XCTAssertNil(store.registeredAction(QuickAction.tasks.registrationID))
        }
    }

    @MainActor func testStartupCollisionIsReportedAndCanBeRepaired() {
        isolated { store, _ in
            let driver = Registry()
            driver.unavailable = store.binding(for: .tasks)
            store.activate(driver)
            XCTAssertNotNil(store.issue(for: .tasks))
            XCTAssertNil(store.registeredAction(QuickAction.tasks.registrationID))
            XCTAssertEqual(driver.keys.count, 1)
            driver.unavailable = nil
            XCTAssertNil(store.set(store.binding(for: .tasks), for: .tasks))
            XCTAssertNil(store.issue(for: .tasks))
            XCTAssertEqual(driver.keys.count, 2)
        }
    }

    @MainActor func testValidationAndMenuConflicts() throws {
        try isolated { store, _ in
            XCTAssertNil(KeyChord(code: 8, modifiers: [.command, .capsLock]))
            XCTAssertNil(KeyChord(code: 9000, modifiers: [.shift, .control]))
            for (code, flags): (UInt32, NSEvent.ModifierFlags) in [
                (20, [.option, .command]), (35, [.shift, .command]), (53, [.option, .command]),
                (12, [.control, .command]), (12, [.shift, .command])
            ] {
                let key = try XCTUnwrap(KeyChord(code: code, modifiers: flags))
                XCTAssertNotNil(store.set(key, for: .ports))
            }
            XCTAssertNil(store.binding(for: .ports))
        }
    }

    @MainActor func testFavoritesSearchAndIcons() {
        isolated { store, defaults in
            XCTAssertEqual(store.ordered.first, .tasks)
            XCTAssertEqual(Set(store.ordered), Set(QuickAction.allCases).subtracting([.palette]))
            XCTAssertEqual(store.results(for: " renwu ").first, .tasks)
            XCTAssertEqual(store.results(for: "TASK Manager"), [.tasks])
            XCTAssertEqual(store.results(for: "端口"), [.ports])
            XCTAssertEqual(store.results(for: "快捷键"), [.shortcuts])
            XCTAssertEqual(store.results(for: "内存清理").first, .memory)
            XCTAssertTrue(store.results(for: "nonsenseXYZ").isEmpty)
            store.toggleFavorite(.palette)
            store.toggleFavorite(.charges)
            store.toggleFavorite(.tasks)
            store.restoreDefaults()
            let next = ShortcutStore(defaults)
            XCTAssertEqual(next.ordered.first, .charges)
            XCTAssertFalse(next.isFavorite(.palette))
            XCTAssertFalse(next.isFavorite(.tasks))
            for action in QuickAction.allCases {
                XCTAssertNotNil(NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil), action.title)
            }
        }
    }

    @MainActor func testTaskShortcutReturnsFromOverlaysKeepsZoomAndOnlyOpensTools() {
        isolated { _, defaults in
            let model = Monitor(preferences: ExperiencePreferences(defaults))
            defer { model.fans.shutdown() }
            model.windowVisible = false
            model.prefs.taskFocus = true
            model.showDestination(.shortcuts)
            XCTAssertEqual(model.preferencePane, .shortcuts)
            XCTAssertTrue(model.showOptions)
            model.showDestination(.tasks)
            XCTAssertEqual(model.feature, .tasks)
            XCTAssertTrue(model.workspaceWide)
            model.showDestination(.tasks)
            XCTAssertTrue(model.workspaceWide)
            model.showDestination(.record)
            XCTAssertTrue(model.showRecord)
            model.showDestination(.ports)
            XCTAssertFalse(model.showRecord)
            XCTAssertEqual(model.toolTab, .ports)
            XCTAssertEqual(model.feature, .tools)
            XCTAssertFalse(model.workspaceWide)
            model.showDestination(.disk)
            XCTAssertEqual(model.cleanupMode, .disk)
            model.showDestination(.mole)
            XCTAssertEqual(model.cleanupMode, .mole)
            model.showDestination(.memory)
            XCTAssertEqual(model.cleanupMode, .memory)
            model.showDestination(.compare)
            XCTAssertTrue(model.inspecting)
            model.showDestination(.tasks)
            XCTAssertFalse(model.inspecting)
            XCTAssertTrue(model.canZoomTasks)
            XCTAssertNil(model.start)
        }
    }
}
