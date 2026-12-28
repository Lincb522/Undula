import AppKit
import Observation

/// Keep notification subscriptions separate from the session. Removing a subscription
/// doesn't invalidate an already enqueued delivery, so each start gets a new token.
private final class AwayObservers {
    let token = UUID()
    let center: NotificationCenter
    var tokens: [NSObjectProtocol] = []

    init(_ center: NotificationCenter) { self.center = center }
    deinit {
        for token in tokens { center.removeObserver(token) }
    }
}

@MainActor @Observable final class AwayWatch {
    enum Group: CaseIterable, Hashable, Sendable { case mac, screen, session, power, disk }

    enum Kind: Equatable, Sendable {
        case sleep, wake, screenSleep, screenWake, sessionInactive, sessionActive
        case plugged, unplugged, mount, unmount

        var group: Group {
            switch self {
            case .sleep, .wake: .mac
            case .screenSleep, .screenWake: .screen
            case .sessionInactive, .sessionActive: .session
            case .plugged, .unplugged: .power
            case .mount, .unmount: .disk
            }
        }
    }

    struct Entry: Identifiable {
        let id = UUID()
        let kind: Kind
        let date: Date
        var count = 1
    }

    static let limit = 120
    private(set) var startedAt: Date?
    private(set) var endedAt: Date?
    private(set) var entries: [Entry] = []
    private(set) var clipped = false
    var isRunning: Bool { startedAt != nil && endedAt == nil }

    @ObservationIgnored private let center: NotificationCenter?
    @ObservationIgnored private var observers: AwayObservers?
    @ObservationIgnored private var lastPower: (external: Bool, date: Date)?

    init(center: NotificationCenter? = nil) { self.center = center }

    func start(at date: Date = Date(), external: Bool? = nil) {
        guard !isRunning else { return }
        clear()
        startedAt = date
        lastPower = external.map { ($0, date) }
        let source = AwayObservers(center ?? NSWorkspace.shared.notificationCenter)
        observers = source
        let session = source.token
        let events: [(Notification.Name, Kind)] = [
            (NSWorkspace.willSleepNotification, .sleep),
            (NSWorkspace.didWakeNotification, .wake),
            (NSWorkspace.screensDidSleepNotification, .screenSleep),
            (NSWorkspace.screensDidWakeNotification, .screenWake),
            (NSWorkspace.sessionDidResignActiveNotification, .sessionInactive),
            (NSWorkspace.sessionDidBecomeActiveNotification, .sessionActive),
            (NSWorkspace.didMountNotification, .mount),
            (NSWorkspace.didUnmountNotification, .unmount),
        ]
        for (name, kind) in events {
            // Never inspect userInfo: volume notifications may include a path or URL.
            let token = source.center.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.observers?.token == session else { return }
                    self.record(kind, at: Date())
                }
            }
            source.tokens.append(token)
        }
    }

    /// A sampler result can arrive after the IOKit callback for a more recent change.
    func power(external: Bool?, at date: Date) {
        guard isRunning, let startedAt, date >= startedAt, let external else { return }
        if let previous = lastPower {
            guard date >= previous.date else { return }
            if previous.external != external {
                record(external ? .plugged : .unplugged, at: date)
            }
        }
        lastPower = (external, date)
    }

    func record(_ kind: Kind, at date: Date) {
        guard isRunning, let startedAt, date >= startedAt else { return }
        // Group bursts, even when different subsystems notify together. A reverse
        // transition in the same group always starts a distinct row. Mount counts
        // are notifications, not a count of unique devices.
        if let i = entries.firstIndex(where: { $0.kind.group == kind.group }),
           entries[i].kind == kind, (0...2).contains(date.timeIntervalSince(entries[i].date)) {
            entries[i].count += 1
            return
        }
        let position = entries.firstIndex { $0.date <= date } ?? entries.endIndex
        entries.insert(Entry(kind: kind, date: date), at: position)
        if entries.count > Self.limit {
            entries.removeLast()
            clipped = true
        }
    }

    func stop(at date: Date = Date()) {
        guard isRunning, let startedAt else { return }
        observers = nil
        lastPower = nil
        endedAt = max(date, entries.first?.date ?? startedAt)
    }

    func clear() {
        observers = nil
        lastPower = nil
        startedAt = nil
        endedAt = nil
        entries.removeAll()
        clipped = false
    }
}
