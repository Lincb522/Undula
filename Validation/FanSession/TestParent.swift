import AppKit

@main enum DummyApp {
    @MainActor static func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<160 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
        precondition(condition(), "Timed out in \(mode): \(FanBridge.events)")
    }

    @MainActor static func main() async {
        let center = FanCenter()
        let continuous = mode.hasPrefix("continuous")
        center.duration = continuous ? .continuous : .one
        center.show(true)
        await waitFor { center.confirmedAt != nil }
        print("ready", center.ready, center.target)
        let blockers: [String: FanBridge.Issue] = [
            "missing": .missing, "owner": .owner, "no-temperature": .temperatureMissing, "conflict": .menu,
        ]
        if let expected = blockers[mode] {
            precondition(center.issue == expected && !center.ready)
            center.lock(rpm: center.target, minutes: .one)
            precondition(!center.isActive && center.expires == nil)
            center.shutdown()
            return
        }
        precondition(center.ready && center.target == 2400)
        if mode == "hidden" {
            center.show(false)
            precondition(!center.ready)
            center.lock(rpm: center.target, minutes: .one)
            precondition(!center.isActive && center.expires == nil)
            center.shutdown()
            return
        }
        center.lock(rpm: center.target, minutes: center.duration)
        precondition(center.isActive && !center.ready)
        precondition((center.expires == nil) == continuous)
        if mode == "late-thermal" || mode == "late-conflict" || mode == "thermal" || mode == "continuous-thermal" {
            await waitFor { !center.isActive }
            precondition(center.expires == nil)
            center.shutdown()
            return
        }
        if continuous { center.show(false) }
        await waitFor { FanBridge.events.filter { $0 == "heartbeat" }.count >= 2 }
        precondition(center.isActive && !center.restoring && FanBridge.heldTarget == 2400)
        if mode == "crash" || mode == "continuous-crash" { _exit(0) }
        if mode == "timeout" || mode == "continuous-timeout" {
            sleep(6)
            precondition(FanBridge.events.last == "release")
        } else {
            center.restore()
        }
        await waitFor { !center.isActive && !center.restoring }
        precondition(center.expires == nil && !center.recoveryUnconfirmed && FanBridge.events.last == "release")
        print("final", center.note as Any)
        center.shutdown()
    }
}
