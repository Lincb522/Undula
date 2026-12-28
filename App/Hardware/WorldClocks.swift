import SwiftUI

/// Calendar and zone logic is independent of the system location and network.
enum WorldClockRules {
    static let limit = 3

    static func normalized(_ identifiers: [String]) -> [String] {
        var valid: [String] = []
        for id in identifiers {
            guard let zone = TimeZone(identifier: id), !valid.contains(zone.identifier) else { continue }
            valid.append(zone.identifier)
            if valid.count == limit { break }
        }
        return valid
    }

    static func dayOffset(at date: Date, zone: TimeZone, local: TimeZone) -> Int {
        // Compare local civil dates, not elapsed hours. A daylight-saving day may be 23 or 25 hours.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone.gmt
        func midnight(_ zone: TimeZone) -> Date {
            utc.startOfDay(for: date.addingTimeInterval(Double(zone.secondsFromGMT(for: date))))
        }
        return utc.dateComponents([.day], from: midnight(local), to: midnight(zone)).day ?? 0
    }

    static func offset(at date: Date, zone: TimeZone) -> String {
        let seconds = zone.secondsFromGMT(for: date)
        let minutes = abs(seconds) / 60
        let suffix = minutes % 60 == 0 ? "" : String(format: ":%02d", minutes % 60)
        return "UTC" + (seconds < 0 ? "−" : "+") + String(minutes / 60) + suffix
    }

    static func clock(at date: Date, zone: TimeZone) -> (hour: Int, minute: Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let time = calendar.dateComponents([.hour, .minute], from: date)
        return (time.hour ?? 0, time.minute ?? 0)
    }
}

private struct ClockCity: Identifiable {
    let zone: TimeZone
    let title: String
    var id: String { zone.identifier }

    init(_ zone: TimeZone, formatter: DateFormatter) {
        self.zone = zone
        formatter.timeZone = zone
        let localized = formatter.string(from: Date())
        let fallback = zone.identifier.split(separator: "/").last.map(String.init) ?? zone.identifier
        title =
            localized.isEmpty || localized.hasPrefix("未知")
            ? fallback.replacingOccurrences(of: "_", with: " ") : localized
    }

    static func formatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "VVV"
        return formatter
    }

    static let choices: [ClockCity] = {
        let formatter = ClockCity.formatter()
        return TimeZone.knownTimeZoneIdentifiers.compactMap { TimeZone(identifier: $0) }
            .map { ClockCity($0, formatter: formatter) }
            .sorted { $0.id < $1.id }
    }()

    func matches(_ text: String) -> Bool {
        text.isEmpty || title.localizedCaseInsensitiveContains(text)
            || id.replacingOccurrences(of: "_", with: " ").localizedCaseInsensitiveContains(text)
    }
}

struct WorldClocks: View {
    private static let key = "hardware.clock.zones"
    private let defaults: UserDefaults
    @State private var selected: [String]
    @State private var editing = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        _selected = State(initialValue: WorldClockRules.normalized(defaults.stringArray(forKey: Self.key) ?? []))
    }

    private var cities: [ClockCity] {
        let zones = selected.compactMap { TimeZone(identifier: $0) }
        let formatter = ClockCity.formatter()
        return (zones.isEmpty ? [TimeZone.current] : zones).map { ClockCity($0, formatter: formatter) }
    }

    var body: some View {
        VStack(spacing: 9) {
            HStack(spacing: 9) {
                Image(systemName: "globe").font(.system(size: 17, weight: .semibold))
                Text("世界时钟").font(.system(size: 16, weight: .semibold))
                Spacer()
                Button {
                    editing.toggle()
                } label: {
                    Image(systemName: selected.count >= WorldClockRules.limit ? "ellipsis" : "plus")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 26, height: 26).background(Color.canvasBase, in: Circle())
                }
                .buttonStyle(SoftPress()).help("管理时区").accessibilityLabel("管理时区")
                .popover(isPresented: $editing) {
                    ClockPicker(selected: cities) { input in
                        let ids = WorldClockRules.normalized(input)
                        withAnimation(reduce ? nil : .smooth(duration: 0.2)) { selected = ids }
                        if ids.isEmpty {
                            defaults.removeObject(forKey: Self.key)
                        } else {
                            defaults.set(ids, forKey: Self.key)
                        }
                    }
                }
            }
            TimelineView(.everyMinute) { time in
                let clocks = cities
                VStack(spacing: 0) {
                    ForEach(clocks) { city in
                        row(city, at: time.date, count: clocks.count)
                            .frame(maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 24).padding(.top, 21).padding(.bottom, 15)
        .frame(width: 426, height: 226).modifier(SurfaceStyle())
        .foregroundStyle(Color.onSurface)
    }

    private func row(_ city: ClockCity, at date: Date, count: Int) -> some View {
        let local = TimeZone.current
        let component = WorldClockRules.clock(at: date, zone: city.zone)
        let single = count == 1
        let offset = WorldClockRules.dayOffset(at: date, zone: city.zone, local: local)
        let relative = city.zone == local ? "本地" : [-2: "前天", -1: "昨天", 0: "今天", 1: "明天", 2: "后天"][offset] ?? ""
        let clock = String(format: "%02d:%02d", component.hour, component.minute)
        return HStack(spacing: 12) {
            if !single {
                dial(hours: component.hour, minutes: component.minute).frame(width: 34, height: 34)
            }
            VStack(alignment: .leading, spacing: single ? 8 : 3) {
                if single { Text(clock).font(.value(47)).monospacedDigit().tracking(-1.2) }
                SingleLineText(city.title).font(.system(size: single ? 16 : 14, weight: .semibold)).lineLimit(1)
                Text(relative + "  ·  " + WorldClockRules.offset(at: date, zone: city.zone))
                    .font(.system(size: single ? 13 : 11.5, weight: .medium)).foregroundStyle(Color.subtle)
            }
            Spacer()
            if single {
                dial(hours: component.hour, minutes: component.minute).frame(width: 112, height: 112)
            } else {
                Text(clock).font(.value(count == 2 ? 29 : 23)).monospacedDigit().fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
        .help(city.id)
    }

    private func dial(hours: Int, minutes: Int) -> some View {
        Canvas { context, size in
            let radius = min(size.width, size.height) / 2
            let large = radius > 25
            context.translateBy(x: radius, y: radius)
            func dot(_ r: CGFloat, _ color: Color) {
                context.fill(
                    Path(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2)), with: .color(color))
            }
            func hand(_ turns: Double, _ from: CGFloat, _ to: CGFloat, _ width: CGFloat, _ color: Color) {
                var copy = context
                copy.rotate(by: .degrees(turns * 360))
                var line = Path()
                line.move(to: CGPoint(x: 0, y: -radius * from))
                line.addLine(to: CGPoint(x: 0, y: -radius * to))
                copy.stroke(line, with: .color(color), style: .init(lineWidth: width, lineCap: .round))
            }
            dot(radius, .canvasBase)
            if large {
                for index in 0..<12 {
                    hand(Double(index) / 12, 0.81, 0.89, 2, index % 3 == 0 ? .onSurface : .subtle.opacity(0.4))
                }
            }
            hand(Double(hours % 12) / 12 + Double(minutes) / 720, 0, 0.42, large ? 5 : 2.4, .onSurface)
            hand(Double(minutes) / 60, 0, 0.68, large ? 3 : 1.7, .onSurface)
            dot(large ? 6 : 3.4, .onSurface)
            dot(large ? 4 : 2.1, .sunny)
        }
        .accessibilityHidden(true)
    }
}

private struct ClockPicker: View {
    let selected: [ClockCity]
    let update: ([String]) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let ids = selected.map(\.id)
        let full = ids.count >= WorldClockRules.limit
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = ClockCity.choices.filter { !ids.contains($0.id) && $0.matches(term) }
        VStack(spacing: 12) {
            HStack {
                Text("世界时钟").font(.system(size: 16, weight: .semibold))
                Spacer()
                Text("\(ids.count) / \(WorldClockRules.limit)").foregroundStyle(Color.subtle)
                Button("完成") { dismiss() }.fontWeight(.medium).buttonStyle(QuietButton())
            }
            ForEach(selected) { city in
                HStack {
                    label(city)
                    Spacer()
                    Button {
                        update(ids.filter { $0 != city.id })
                    } label: {
                        Image(systemName: "minus").frame(width: 25, height: 25)
                            .background(Color.canvasBase, in: Circle())
                    }
                    .buttonStyle(SoftPress()).accessibilityLabel("移除" + city.title)
                    .disabled(ids.count == 1 && city.zone == .current)
                }
            }
            if full {
                Text("最多显示三个时区，可移除后再添加。").foregroundStyle(Color.subtle)
            } else {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.subtle)
                    TextField("搜索城市或时区", text: $query).textFieldStyle(.plain)
                }
                .padding(.horizontal, 11).frame(height: 33)
                .background(Color.canvasBase, in: .rect(cornerRadius: 10))
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(matches) { city in
                            Button {
                                update(ids + [city.id])
                                query = ""
                            } label: {
                                HStack {
                                    label(city)
                                    Spacer()
                                    Image(systemName: "plus").foregroundStyle(Color.subtle)
                                }
                                .padding(.horizontal, 5).frame(height: 39).contentShape(Rectangle())
                            }
                            .buttonStyle(QuietButton())
                            .accessibilityLabel("添加" + city.title + " " + city.id)
                        }
                    }
                }
                .frame(height: 164)
                .overlay { if matches.isEmpty { Text("未找到其他时区").foregroundStyle(Color.subtle) } }
            }
        }
        .padding(20).frame(width: 308)
        .font(.system(size: 13)).foregroundStyle(Color.onSurface)
        .environment(\.colorScheme, .light)
    }

    private func label(_ city: ClockCity) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SingleLineText(city.title).fontWeight(.medium)
            SingleLineText(city.id).font(.system(size: 11)).foregroundStyle(Color.subtle)
        }
        .lineLimit(1)
    }
}
