import AppKit
import XCTest
@testable import Qifu

final class QuickPanelTests: XCTestCase {
    // Use an unhosted field editor. These tests neither steal focus nor register hotkeys.
    @MainActor func testKeyboardWrapAndFavoriteReorderingPreserveAction() throws {
        let suite = "QuickPanelTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ShortcutStore(defaults)
        var calls: [QuickAction?] = []
        let session = QuickPanelSession(store: store) { calls.append($0) }
        let field = NSTextField()
        let editor = NSTextView()
        let last = try XCTUnwrap(store.ordered.last)

        XCTAssertTrue(session.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveUp(_:))))
        XCTAssertEqual(session.selection, last)
        XCTAssertTrue(session.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))))
        XCTAssertEqual(session.selection, store.ordered.first)
        session.toggleFavorite(last)
        XCTAssertEqual(store.ordered.first, last)
        XCTAssertTrue(session.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(calls, [last])
    }

    @MainActor func testCompositionEmptySearchAndCommit() throws {
        let suite = "QuickPanelTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ShortcutStore(defaults)
        var calls: [QuickAction?] = []
        let session = QuickPanelSession(store: store) { calls.append($0) }
        let field = NSTextField()
        let editor = NSTextView()
        session.field = field
        let change = Notification(name: NSControl.textDidChangeNotification, object: field)
        let enter = #selector(NSResponder.insertNewline(_:))
        let cancel = #selector(NSResponder.cancelOperation(_:))

        editor.setMarkedText("ren", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertFalse(session.control(field, textView: editor, doCommandBy: enter))
        XCTAssertFalse(session.control(field, textView: editor, doCommandBy: cancel))
        editor.unmarkText()
        _ = session.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:)))
        field.stringValue = "不存在的操作"
        session.controlTextDidChange(change)
        XCTAssertTrue(session.control(field, textView: editor, doCommandBy: enter))
        XCTAssertTrue(calls.isEmpty)
        field.stringValue = "任务管理"
        session.controlTextDidChange(change)
        XCTAssertTrue(session.control(field, textView: editor, doCommandBy: enter))
        XCTAssertTrue(session.control(field, textView: editor, doCommandBy: cancel))
        XCTAssertEqual(calls, [.tasks, nil])
    }
}
