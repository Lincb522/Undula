import ActivityKit
import Foundation
import Observation

/// Keep enough state for hour-long recordings without retaining a second time series.
struct RecordedEnergy: Codable, Sendable {
    private(set) var joules = 0.0
    private(set) var seconds = 0.0
    private var prior: Date?
    private var watts: Double?
    var wh: Double? { seconds > 0 ? joules / 3600 : nil }
    mutating func add(_ value: Double?, at date: Date, reset: Bool) {
        guard let value, value.isFinite, value >= 0 else {
            prior = nil
            watts = nil
            return
        }
        if !reset, let prior, let watts {
            let dt = date.timeIntervalSince(prior)
            if dt > 0, dt <= 12 {
                joules += watts * dt
                seconds += dt
            }
        }
        prior = date
        watts = value
    }
}

/// Throughput describes the interval ending at the current sample. Exclude the first
/// interval of a recording, pauses, and missing rates instead of interpolating bytes.
struct RecordedTransfer: Codable, Sendable {
    private(set) var seconds = 0.0
    private(set) var megabytes = 0.0
    var total: Double? { seconds > 0 ? megabytes : nil }

    mutating func add(_ rate: Double?, seconds dt: TimeInterval) {
        guard dt > 0, dt <= 12, let rate, rate.isFinite, rate >= 0 else { return }
        let next = megabytes + rate * dt
        guard next.isFinite else { return }
        seconds += dt
        megabytes = next
    }
}

/// The optional container keeps summaries from releases before 0.6 readable.
struct RecordedMetrics: Codable, Sendable {
    private(set) var cpuSamples = 0
    private var cpuSum = 0.0
    var cpuMean: Double? { cpuSamples > 0 ? cpuSum / Double(cpuSamples) : nil }
    private(set) var gpuPeak: Double?
    private(set) var hottestCPU: Int?
    private(set) var downloaded = RecordedTransfer()
    private(set) var uploaded = RecordedTransfer()
    private(set) var diskRead = RecordedTransfer()
    private(set) var diskWritten = RecordedTransfer()
    private var previous: Date?

    mutating func add(_ sample: MachineSample) {
        if let load = sample.cpu, (0...100).contains(load) {
            cpuSamples += 1
            cpuSum += load
        }
        if let load = sample.hardware.gpuPercent, (0...100).contains(load) {
            gpuPeak = max(gpuPeak ?? 0, load)
        }
        if let temp = sample.sensors.cpu.filter({ (1...115).contains($0) }).max() {
            hottestCPU = max(hottestCPU ?? 0, temp)
        }
        defer { previous = sample.date }
        guard let previous, !sample.beginsSampling else { return }
        let dt = sample.date.timeIntervalSince(previous)
        downloaded.add(sample.downMB, seconds: dt)
        uploaded.add(sample.upMB, seconds: dt)
        diskRead.add(sample.hardware.readMB, seconds: dt)
        diskWritten.add(sample.hardware.writeMB, seconds: dt)
    }
}

struct PerformanceRecord: Identifiable, Codable, Sendable {
    var id = UUID()
    let start: Date
    let deadline: Date
    var finish: Date?
    var label: String? = nil
    var metrics: RecordedMetrics?
    var cpu: Double?
    var ram: Double?
    var pressure = "未知"
    var samples = 0
    var systemEnergy: RecordedEnergy?
    var batteryEnergy: RecordedEnergy?
    mutating func add(_ sample: MachineSample) {
        guard sample.date >= start, sample.date <= deadline else { return }
        if metrics == nil { metrics = RecordedMetrics() }
        metrics?.add(sample)
        if let value = sample.cpu, (0...100).contains(value) { cpu = max(cpu ?? 0, value) }
        if let value = sample.memoryGB, value.isFinite, value >= 0 { ram = max(ram ?? 0, value) }
        if systemEnergy == nil { systemEnergy = RecordedEnergy() }
        if batteryEnergy == nil { batteryEnergy = RecordedEnergy() }
        systemEnergy?.add(sample.systemWatts, at: sample.date, reset: sample.beginsSampling)
        batteryEnergy?.add(sample.powerWatts, at: sample.date, reset: sample.beginsSampling)
        let ranking = ["未知", "正常", "警告", "严重"]
        if (ranking.firstIndex(of: sample.pressure) ?? 0) > (ranking.firstIndex(of: pressure) ?? 0) {
            pressure = sample.pressure
        }
        samples += 1
    }
}

@available(macOS 27.3, *)
extension PerformanceRecord {
    fileprivate func content(now: Date) -> ActivityContent<RecordingAttributes.ContentState> {
        .init(
            state: .init(
                peakCPU: cpu.map { Int($0.rounded()) }, peakRAM: ram, pressure: pressure, complete: finish != nil),
            staleDate: finish == nil ? min(deadline, now.addingTimeInterval(90)) : nil)
    }
}

@MainActor @Observable final class Recorder {
    private(set) var active: PerformanceRecord?
    private(set) var recent: [PerformanceRecord] = []
    private(set) var message = ""
    private(set) var remaining = ""
    private var liveID: String?
    private var lastUpdate = Date.distantPast
    @ObservationIgnored private var ending: Task<Void, Never>?
    var isEnding: Bool { ending != nil }
    private let defaults: UserDefaults
    private let key = "performance.sessions.v1"
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: key),
            let records = try? JSONDecoder().decode([PerformanceRecord].self, from: data)
        {
            recent = records
        }
    }
    func removeHistory() {
        recent = []
        defaults.removeObject(forKey: key)
    }
    func rename(_ id: UUID, to label: String) {
        guard let index = recent.firstIndex(where: { $0.id == id }) else { return }
        let name = label.components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        recent[index].label = name.isEmpty ? nil : String(name.prefix(40))
        persist()
    }
    func remove(_ id: UUID) {
        recent.removeAll { $0.id == id }
        persist()
    }
    private func persist() {
        if let data = try? JSONEncoder().encode(recent) { defaults.set(data, forKey: key) }
    }
    @discardableResult
    func saveRetrospective(_ record: PerformanceRecord) -> Bool {
        guard let finish = record.finish, finish > record.start, finish <= record.deadline,
            record.samples >= 2, record.id != active?.id,
            !recent.contains(where: { $0.id == record.id })
        else { return false }
        return insert(record)
    }

    private func insert(_ record: PerformanceRecord) -> Bool {
        let next = [record] + Array(recent.prefix(29))
        guard let data = try? JSONEncoder().encode(next) else { return false }
        defaults.set(data, forKey: key)
        recent = next
        return true
    }
    func discardOrphans() {
        if #available(macOS 27.3, *) {
            for old in Activity<RecordingAttributes>.activities where old.id != liveID {
                Task { await old.end(nil, dismissalPolicy: .immediate) }
            }
        }
    }
    func begin(minutes: Int, live: Bool, now: Date = Date()) {
        guard active == nil, minutes > 0, minutes <= 60 else { return }
        let r = PerformanceRecord(start: now, deadline: now.addingTimeInterval(Double(minutes * 60)))
        active = r
        updateTime(now)
        message = "仅在本机记录"
        guard live else { return }
        if #available(macOS 27.3, *) {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else {
                message = "系统实时活动未启用，继续本机记录"
                return
            }
            do {
                let attrs = RecordingAttributes(start: r.start, deadline: r.deadline)
                let live = try Activity.request(attributes: attrs, content: r.content(now: now))
                liveID = live.id
                message = "已启动系统实时活动"
                lastUpdate = now
            } catch {
                message = "本机记录中 · 实时活动启动失败，\(error.localizedDescription)"
            }
        } else {
            message = "本机记录中 · 系统实时活动需要 macOS 27.3"
        }
    }
    func updateTime(_ now: Date) {
        guard let active else { return }
        let seconds = Int(max(0, min(3600, active.deadline.timeIntervalSince(now))).rounded(.up))
        remaining = String(format: "%02d:%02d", seconds / 60, seconds % 60)
        if seconds == 0 { end(at: active.deadline) }
    }
    func ingest(_ sample: MachineSample) {
        guard var r = active else { return }
        r.add(sample)
        active = r
        updateTime(sample.date)
        guard active != nil, let id = liveID, sample.date.timeIntervalSince(lastUpdate) >= 15 else { return }
        lastUpdate = sample.date
        if #available(macOS 27.3, *) {
            guard let item = Activity<RecordingAttributes>.activities.first(where: { $0.id == id }),
                item.activityState == .active || item.activityState == .stale
            else {
                message = "系统实时活动已关闭，继续本机记录"
                liveID = nil
                return
            }
            Task { await item.update(r.content(now: sample.date)) }
        }
    }
    func end(at date: Date = Date()) {
        guard var r = active else { return }
        r.finish = max(r.start, min(r.deadline, date))
        active = nil
        remaining = ""
        message = insert(r) ? "已保存到本机" : "记录保存失败"
        if #available(macOS 27.3, *), let id = liveID,
            let item = Activity<RecordingAttributes>.activities.first(where: { $0.id == id })
        {
            let previous = ending
            ending = Task { [weak self] in
                await previous?.value
                await item.end(r.content(now: date), dismissalPolicy: .immediate)
                if self?.mostRecentEnding == id { self?.ending = nil }
            }
            mostRecentEnding = id
        }
        liveID = nil
    }
    @ObservationIgnored private var mostRecentEnding: String?
    func finishForExit() async {
        end()
        await ending?.value
    }
}
