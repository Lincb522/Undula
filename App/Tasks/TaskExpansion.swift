import Darwin
import Foundation

/// Expand only launchd by default, so a normal system snapshot never opens to one giant closed group.
/// The exceptions are identities, never bare PIDs. Searches get their own disclosure state.
struct TaskDisclosure {
    enum Default { case initial, expanded, collapsed }
    private var mode: Default
    private var exceptions: Set<RunningID> = []

    init(_ mode: Default = .initial) { self.mode = mode }

    func isOpen(_ id: RunningID) -> Bool {
        let normallyOpen = mode == .expanded || (mode == .initial && id.pid == 1)
        return normallyOpen != exceptions.contains(id)
    }

    mutating func toggle(_ id: RunningID) {
        if exceptions.remove(id) == nil { exceptions.insert(id) }
    }

    mutating func prune(_ live: Set<RunningID>) {
        if !exceptions.isEmpty { exceptions.formIntersection(live) }
    }
}

enum TaskColumn: Hashable {
    case metric(TaskSort)
    case threads, parent, owner

    static let standard: [Self] = TaskSort.allCases.map { .metric($0) }
    static let extended: [Self] = standard + [.threads, .parent, .owner]

    var title: String {
        switch self {
        case .metric(let field): field.rawValue
        case .threads: "线程"
        case .parent: "父进程"
        case .owner: "用户"
        }
    }

    var startsAscending: Bool {
        self != .metric(.cpu) && self != .metric(.memory) && self != .threads
    }

    func sorted(_ tasks: [RunningTask], ascending: Bool) -> [RunningTask] {
        if case .metric(let field) = self { return field.sorted(tasks, ascending: ascending) }
        return tasks.sorted { a, b in
            let x = ascending ? a : b
            let y = ascending ? b : a
            switch self {
            case .threads:
                if a.threads == nil || b.threads == nil {
                    if a.threads != b.threads { return a.threads != nil }
                } else if let u = x.threads, let v = y.threads, u != v {
                    return u < v
                }
            case .parent:
                if x.parent != y.parent { return x.parent < y.parent }
            case .owner:
                if x.uid != y.uid { return x.uid < y.uid }
            case .metric: break
            }
            return a.id.pid < b.id.pid
        }
    }
}

/// A preordered, flat collection keeps the scrolling list lazy, even when every branch is open.
/// Scope and activity filters are applied by the caller before building the parent links.
struct TaskOutline {
    struct Row: Identifiable {
        let task: RunningTask
        var id: RunningID { task.id }
        var depth = 0
        var children = 0
        var open = false
        var context = false
    }

    let rows: [Row]
    let matches: Int
    let byPID: [pid_t: RunningTask]
    let allOpen: Bool
    private var forest: [pid_t: pid_t]?

    init(
        _ tasks: [RunningTask], grouped: Bool, query: String, disclosure: TaskDisclosure,
        column: TaskColumn = .metric(.cpu), ascending: Bool = false
    ) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // During process turnover a stale record must not acquire the new process's children or selection.
        let index = Dictionary(
            tasks.map { ($0.id.pid, $0) },
            uniquingKeysWith: { a, b in
                Self.startsAfter(a.id, b.id) ? a : b
            })
        byPID = index
        let sorted = column.sorted(Array(index.values), ascending: ascending)
        guard grouped else {
            rows = sorted.compactMap { $0.matches(term) ? Row(task: $0) : nil }
            matches = rows.count
            allOpen = false
            return
        }

        var parents = [pid_t: pid_t]()
        for task in sorted {
            if let parent = Self.parent(of: task, in: index) { parents[task.id.pid] = parent.id.pid }
        }
        // A damaged snapshot can contain a cycle of equal start times. Sever just one edge,
        // deterministically, independent of sorting. Neither this walk nor the flattening recurses.
        var visited = Set<pid_t>()
        for task in sorted where !visited.contains(task.id.pid) {
            var path: [pid_t] = []
            var pid = task.id.pid
            while visited.insert(pid).inserted {
                path.append(pid)
                guard let parent = parents[pid] else { break }
                pid = parent
            }
            if parents[pid] != nil, let start = path.firstIndex(of: pid), let root = path[start...].min() {
                parents.removeValue(forKey: root)
            }
        }

        forest = parents
        var included = Set<pid_t>()
        var hits = Set<pid_t>()
        if !term.isEmpty {
            for task in sorted where task.matches(term) {
                hits.insert(task.id.pid)
                var pid = task.id.pid
                while included.insert(pid).inserted, let parent = parents[pid] { pid = parent }
            }
        }
        matches = term.isEmpty ? sorted.count : hits.count

        var roots: [pid_t] = []
        var children = [pid_t: [pid_t]]()
        for task in sorted where term.isEmpty || included.contains(task.id.pid) {
            let pid = task.id.pid
            if let parent = parents[pid] {
                children[parent, default: []].append(pid)
            } else {
                roots.append(pid)
            }
        }

        var output: [Row] = []
        var stack = roots.reversed().map { ($0, 0) }
        var expanded = 0
        while let (pid, depth) = stack.popLast() {
            guard let task = index[pid] else { continue }
            let group = children[pid] ?? []
            let open = !group.isEmpty && disclosure.isOpen(task.id)
            output.append(
                Row(
                    task: task, depth: depth, children: group.count, open: open,
                    context: !term.isEmpty && !hits.contains(pid)))
            if open {
                expanded += 1
                for child in group.reversed() { stack.append((child, depth + 1)) }
            }
        }
        rows = output
        allOpen = !children.isEmpty && expanded == children.count
    }

    private static func startsAfter(_ a: RunningID, _ b: RunningID) -> Bool {
        (a.seconds, a.microseconds) > (b.seconds, b.microseconds)
    }

    static func parent(of task: RunningTask, in index: [pid_t: RunningTask]) -> RunningTask? {
        guard task.id.pid > 1, task.parent > 0, task.id.pid != task.parent,
            let parent = index[task.parent], !startsAfter(parent.id, task.id)
        else { return nil }
        return parent
    }

    func parent(of task: RunningTask) -> RunningTask? {
        if let forest { return forest[task.id.pid].flatMap { byPID[$0] } }
        return Self.parent(of: task, in: byPID)
    }

    func children(of id: RunningID) -> [RunningTask] {
        guard pinned(id) != nil else { return [] }
        let children = byPID.values.filter { $0.parent == id.pid && parent(of: $0)?.id == id }
        return TaskSort.cpu.sorted(children, ascending: false)
    }

    /// Open only the path to the new selection. The forest has already had any cycles removed.
    func revealing(_ id: RunningID, in state: TaskDisclosure) -> TaskDisclosure {
        var next = state
        guard forest != nil, var child = pinned(id) else { return next }
        while let parent = parent(of: child) {
            if !next.isOpen(parent.id) { next.toggle(parent.id) }
            child = parent
        }
        return next
    }

    func pinned(_ id: RunningID) -> RunningTask? {
        guard let task = byPID[id.pid], task.id == id else { return nil }
        return task
    }
}
