import AppKit
import Darwin
import Foundation

/// Unprivileged, single-session helper. Only its parent supplies heartbeats
/// over a private socketpair. Its own crash is covered by the daemon watchdog.
@main enum FanGuard {
    static func main() {
        let args = CommandLine.arguments
        guard getuid() != 0, getuid() == geteuid(), args.count == 4,
            let rpm = Int(args[1]), (1...30000).contains(rpm),
            let minutes = Int(args[2]), let duration = FanDuration(rawValue: minutes),
            let parent = pid_t(args[3]), parent > 1, validParent(parent)
        else { exit(10) }

        let events = NSWorkspace.shared.notificationCenter
        let sleepToken = events.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil, queue: nil
        ) { _ in
            Darwin.shutdown(STDIN_FILENO, SHUT_RDWR)
        }
        let reason = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "监护风扇转速")
        DispatchQueue.global(qos: .userInitiated)
            .async {
                let result = run(rpm: rpm, duration: duration, parent: parent)
                events.removeObserver(sleepToken)
                ProcessInfo.processInfo.endActivity(reason)
                exit(result)
            }
        RunLoop.main.add(Port(), forMode: .default)
        RunLoop.main.run()
    }

    static func validParent(_ parent: pid_t) -> Bool {
        var file = stat()
        var path = [CChar](repeating: 0, count: 4096)
        guard Darwin.getppid() == parent, fstat(STDIN_FILENO, &file) == 0,
            file.st_mode & S_IFMT == S_IFSOCK,
            proc_pidpath(parent, &path, UInt32(path.count)) > 0
        else { return false }
        let app = URL(fileURLWithPath: String(cString: path)).deletingLastPathComponent()
            .deletingLastPathComponent()
        // proc_pidpath may report /private/var while Foundation uses /var.
        let expected = app.resolvingSymlinksInPath().appendingPathComponent("Helpers/QifuFanGuard").path
        return Bundle.main.executableURL?.resolvingSymlinksInPath().path == expected
    }

    static func beat(_ parent: pid_t) -> Bool {
        var p = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        guard poll(&p, 1, 4000) == 1, p.revents == Int16(POLLIN), getppid() == parent else { return false }
        var packet = [UInt8](repeating: 0, count: 16)
        let n = Darwin.read(STDIN_FILENO, &packet, packet.count)
        return n > 0 && packet.prefix(n).allSatisfy { $0 == 1 }
    }

    static func run(rpm: Int, duration: FanDuration, parent: pid_t) -> Int32 {
        let clock = ContinuousClock()
        let end = duration == .continuous ? nil : clock.now.advanced(by: .seconds(duration.rawValue * 60))
        func expired(_ instant: ContinuousClock.Instant) -> Bool {
            end.map { instant >= $0 } ?? false
        }
        var attempted = false
        var result: Int32 = 0
        do {
            try FanBridge.validateInstallation()
            guard !FanBridge.otherAppOpen, try FanBridge.state().idle, beat(parent) else { return 11 }
            try FanBridge.checkTemperature()
            let sample = FanSensor.read()
            guard sample.selectable?.contains(rpm) == true else { return 12 }
            let checkedAt = clock.now
            try FanBridge.checkTemperature()
            guard !FanBridge.otherAppOpen, try FanBridge.state().idle, beat(parent) else { return 11 }
            let latest = FanSensor.read()
            guard latest.fans.count == sample.fans.count, latest.selectable?.contains(rpm) == true,
                ProcessInfo.processInfo.thermalState == .nominal, getppid() == parent,
                !expired(clock.now), clock.now - checkedAt < .seconds(5)
            else { return 12 }
            attempted = true
            guard try FanBridge.send(.set, rpm: rpm).appliedRPM == rpm else { throw FanBridge.Issue.refused }
            let settle = clock.now.advanced(by: .seconds(18))
            var last = clock.now
            var settled = false
            while beat(parent) {
                let now = clock.now
                guard !expired(now), now - last < .seconds(5) else { break }
                last = now
                let state = try FanBridge.state()
                guard state.owns(rpm), !state.safetySuspended, !FanBridge.otherAppOpen else {
                    result = 13
                    break
                }
                try FanBridge.checkTemperature()
                let measured = FanSensor.read()
                guard measured.fans.count == sample.fans.count,
                    measured.fans.allSatisfy({ fan in
                        guard let target = fan.target else { return false }
                        return fan.rpm != nil && target <= rpm + 10 && fan.source != .unknown
                    })
                else {
                    result = 14
                    break
                }
                if measured.tracking(rpm) {
                    settled = true
                } else if settled || now >= settle {
                    result = 14
                    break
                }
                guard getppid() == parent, !expired(clock.now), clock.now - now < .seconds(5) else { break }
                _ = try FanBridge.send(.heartbeat)
            }
        } catch FanBridge.Issue.thermal { result = 15 }
        catch FanBridge.Issue.temperatureMissing { result = 18 }
        catch { result = 16 }
        if attempted && !release(rpm) { return 17 }
        return result
    }

    /// Never cancel an unrelated CLI hold. If the thermal safety override
    /// is active, stop heartbeats; the daemon retains maximum cooling and
    /// releases through its supervised watchdog after cooldown.
    static func release(_ rpm: Int) -> Bool {
        for _ in 0..<3 {
            if let state = try? FanBridge.state() {
                if state.idle { return FanSensor.read().automatic }
                guard state.owns(rpm), !state.safetySuspended else { return false }
                _ = try? FanBridge.send(.release)
            }
            Thread.sleep(forTimeInterval: 0.35)
        }
        return (try? FanBridge.state().idle) == true && FanSensor.read().automatic
    }
}
