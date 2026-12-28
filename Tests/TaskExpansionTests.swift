import Darwin
import XCTest

@testable import Qifu

final class TaskExpansionTests: XCTestCase {
    private func task(
        _ pid: pid_t, parent: pid_t = 1, name: String = "task", start: Int = 10, micros: Int32 = 0,
        cpu: Double = 0, threads: Int32? = nil
    ) -> RunningTask {
        RunningTask(
            id: RunningID(pid: pid, start: timeval(tv_sec: start, tv_usec: micros)),
            parent: parent, uid: 501, name: name, cpu: cpu, resident: nil, threads: threads, app: nil, tool: nil)
    }

    private func snapshot(
        _ tasks: [RunningTask], _ disclosure: TaskDisclosure = TaskDisclosure(.expanded), query: String = "",
        grouped: Bool = true, column: TaskColumn = .metric(.pid), ascending: Bool = true
    ) -> TaskOutline {
        TaskOutline(
            tasks, grouped: grouped, query: query, disclosure: disclosure, column: column, ascending: ascending)
    }

    func testDisclosureAndSiblingSortPreserveNestedBranches() {
        let parent = task(42, cpu: 30)
        let branch = task(43, parent: 42, cpu: 50)
        let tasks = [
            task(1, parent: 0), parent, branch, task(44, parent: 43, cpu: 95), task(45, parent: 42, cpu: 80),
        ]
        var disclosure = TaskDisclosure()
        XCTAssertEqual(snapshot(tasks, disclosure).rows.map(\.id.pid), [1, 42])
        disclosure.toggle(parent.id)
        disclosure.toggle(branch.id)
        let result = snapshot(tasks, disclosure, column: .metric(.cpu), ascending: false)
        XCTAssertEqual(result.rows.map(\.id.pid), [1, 42, 45, 43, 44])
        XCTAssertEqual(result.rows.map(\.depth), [0, 1, 2, 2, 3])
        XCTAssertEqual(result.rows.map(\.children), [1, 2, 0, 1, 0])
        XCTAssertTrue(result.allOpen)
        disclosure.toggle(parent.id)
        let collapsed = snapshot(tasks, disclosure)
        XCTAssertEqual(collapsed.rows.map(\.id.pid), [1, 42])
        XCTAssertFalse(collapsed.allOpen)
        XCTAssertEqual(collapsed.pinned(branch.id)?.id, branch.id)
        disclosure.toggle(parent.id)
        XCTAssertEqual(snapshot(tasks, disclosure).rows.map(\.id.pid), [1, 42, 43, 44, 45])
    }

    func testSearchShowsOnlyMatchesAndAncestorPaths() {
        let tasks = [
            task(2, name: "Xcode"), task(3, parent: 2, name: "BuildService"),
            task(4, parent: 3, name: "swiftc"), task(5, parent: 2, name: "Unrelated"),
            task(16, name: "Other"),
        ]
        let search = snapshot(tasks, query: "  SwifT  ")
        XCTAssertEqual(search.matches, 1)
        XCTAssertEqual(search.rows.map(\.id.pid), [2, 3, 4])
        XCTAssertEqual(search.rows.map(\.context), [true, true, false])
        XCTAssertEqual(snapshot(tasks, query: "4", grouped: false).rows.map(\.id.pid), [4])
        XCTAssertEqual(snapshot(tasks, query: "other").rows.map(\.id.pid), [16])
        XCTAssertEqual(snapshot(tasks, query: "xyz").matches, 0)
        XCTAssertEqual(snapshot(tasks, .init(.collapsed)).rows.map(\.id.pid), [2, 16])
    }

    func testSelfParentCyclesAndMissingParentsProduceFiniteStableForest() {
        let tasks = [
            task(9, parent: 99), task(6, parent: 7), task(7, parent: 8), task(8, parent: 6),
            task(11, parent: 11), task(4, parent: 7),
        ]
        let tree = snapshot(tasks)
        XCTAssertEqual(tree.rows.map(\.id.pid), [6, 8, 7, 4, 9, 11])
        XCTAssertEqual(tree.rows.map(\.depth), [0, 1, 2, 3, 0, 0])
        XCTAssertEqual(snapshot(tasks, query: "4", ascending: false).rows.map(\.id.pid), [6, 8, 7, 4])
        XCTAssertEqual(snapshot(tasks, ascending: false).rows.map(\.id.pid), [11, 9, 6, 8, 7, 4])
    }

    func testPIDReuseNeverRebindsSelectionOrChildren() {
        let old = task(7, micros: 2)
        let replacement = task(7, micros: 8)
        let before = task(19, parent: 7, micros: 4)
        let after = task(23, parent: 7, micros: 9)
        var state = TaskDisclosure()
        state.toggle(old.id)
        let tree = snapshot([replacement, old, after, before], state)
        XCTAssertNil(tree.pinned(old.id))
        XCTAssertEqual(tree.pinned(replacement.id)?.id, replacement.id)
        XCTAssertEqual(tree.rows.map(\.id.pid), [7, 19])
        XCTAssertEqual(tree.rows.first?.children, 1)
        XCTAssertFalse(tree.rows.first?.open ?? true)
        state.prune([replacement.id, before.id, after.id])
        XCTAssertFalse(state.isOpen(old.id))
        state.toggle(replacement.id)
        XCTAssertEqual(snapshot([before, replacement, after], state).rows.map(\.id.pid), [7, 23, 19])
    }

    func testFlatModeSortsThreadsGloballyAndKeepsMissingReadingsLast() {
        let tasks = [task(8, threads: 4), task(3, threads: nil), task(4, parent: 8, threads: 20)]
        let flat = snapshot(tasks, grouped: false, column: .threads, ascending: false)
        XCTAssertEqual(flat.rows.map(\.id.pid), [4, 8, 3])
        XCTAssertEqual(flat.rows.map(\.depth), [0, 0, 0])
        XCTAssertEqual(snapshot(tasks, grouped: false, column: .threads).rows.map(\.id.pid), [8, 4, 3])
    }

    func testRevealOpensOnlyTheSelectedPathAndRanksDirectChildren() {
        let root = task(2)
        let branch = task(3, parent: 2, cpu: 14)
        let target = task(4, parent: 3, cpu: 160)
        let other = task(5, parent: 2, cpu: 30)
        let source = [root, branch, target, other, task(6, parent: 5)]
        let tree = snapshot(source, .init(.collapsed))
        XCTAssertEqual(tree.children(of: root.id).map(\.id.pid), [5, 3])
        XCTAssertEqual(tree.parent(of: target)?.id, branch.id)
        let state = tree.revealing(target.id, in: .init(.collapsed))
        XCTAssertEqual(snapshot(source, state).rows.map(\.id.pid), [2, 3, 4, 5])
        XCTAssertFalse(state.isOpen(other.id))
        XCTAssertTrue(tree.children(of: task(2, micros: 7).id).isEmpty)
    }

    func testLongHierarchyIsIterative() {
        let tasks = (2...8001).map { task(pid_t($0), parent: pid_t($0 - 1)) }
        let tree = snapshot(tasks, query: "8001", ascending: false)
        XCTAssertEqual(tree.matches, 1)
        XCTAssertEqual(tree.rows.count, 8000)
        XCTAssertEqual(tree.rows.last?.depth, 7999)
    }
}
