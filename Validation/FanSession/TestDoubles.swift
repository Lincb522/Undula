import Foundation

enum AppBrand { static let name = "Undula" }
let mode = ProcessInfo.processInfo.environment["FANS_FAKE_TEST"] ?? "normal"

enum FanSensor { static func read() -> FanProbe { FanProbe(target: FanBridge.heldTarget) } }
struct FanProbe {
    static let reading = FanProbe(target: nil)
    let target: Int?
    var fans: [FanReading] { [FanReading(target: target ?? 0, source: automatic ? .system : .manual)] }
    var automatic: Bool { target == nil }
    var selectable: ClosedRange<Int>? { automatic ? 2317...6550 : nil }
    func tracking(_ rpm: Int) -> Bool { target == rpm }
}
struct FanReading {
    enum Mode { case system, manual, unknown }
    var rpm: Int? { target }
    let target: Int?
    let source: Mode
}
enum FanDuration: Int { case continuous = 0, one = 1, three = 3, five = 5 }
enum FanBridge {
    // The separate guard and parent share the mock daemon state via the event log.
    // Every test uses the initial 2400 RPM target; the previous hard-coded 4000
    // meant the guard would release immediately on its first tracking check.
    static let log = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FANS_FAKE_LOG"]!)
    static var events: [Substring] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n")
    }
    static var heldTarget: Int? {
        guard let last = events.last, last == "set" || last == "heartbeat" else { return nil }
        return 2400
    }
    static var checks = 0
    enum Issue: Error { case refused, thermal, occupied, menu, offline, missing, owner, helper, temperatureMissing }
    enum Verb: String { case heartbeat, release, set }
    struct Reply { let appliedRPM: Int? }
    struct State {
        var idle: Bool { heldTarget == nil }
        var safetySuspended: Bool { false }
        func owns(_ rpm: Int) -> Bool { heldTarget == rpm }
    }
    static var otherAppOpen: Bool {
        mode == "conflict" || (CommandLine.arguments.count == 4 && mode == "late-conflict" && checks >= 2)
    }
    static func validateInstallation() throws {
        if mode == "missing" { throw Issue.missing }
        if mode == "owner" { throw Issue.owner }
    }
    static func state() throws -> State { .init() }
    static func checkTemperature() throws {
        checks += 1
        if CommandLine.arguments.count == 4 && mode == "late-thermal" && checks == 2 { throw Issue.thermal }
        if mode == "no-temperature" { throw Issue.temperatureMissing }
        if heldTarget != nil && (mode == "thermal" || mode == "continuous-thermal") { throw Issue.thermal }
    }
    static func send(_ v: Verb, rpm: Int? = nil) throws -> Reply {
        if v == .set { precondition(heldTarget == nil && rpm == 2400) }
        else { precondition(heldTarget != nil) }
        let f = try FileHandle(forWritingTo: log)
        defer { try? f.close() }
        try f.seekToEnd()
        try f.write(contentsOf: Data((v.rawValue + "\n").utf8))
        return Reply(appliedRPM: rpm)
    }
}
