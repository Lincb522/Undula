import AppKit
import Observation
import Carbon.HIToolbox

struct KeyChord: Hashable, Codable {
    let code: UInt32
    private let flags: UInt
    var modifiers: NSEvent.ModifierFlags { .init(rawValue: flags) }
    private static let allowed: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    // Physical keys keep working when switching between English and Chinese input.
    private static let labels: [UInt32: String] = [
        0:"A", 1:"S", 2:"D", 3:"F", 4:"H", 5:"G", 6:"Z", 7:"X", 8:"C", 9:"V",
        11:"B", 12:"Q", 13:"W", 14:"E", 15:"R", 16:"Y", 17:"T", 18:"1", 19:"2",
        20:"3", 21:"4", 22:"6", 23:"5", 24:"=", 25:"9", 26:"7", 27:"-", 28:"8",
        29:"0", 30:"]", 31:"O", 32:"U", 33:"[", 34:"I", 35:"P", 36:"↩", 37:"L",
        38:"J", 39:"'", 40:"K", 41:";", 42:"\\", 43:",", 44:"/", 45:"N", 46:"M",
        47:".", 49:"空格", 50:"｀", 53:"Esc", 123:"←", 124:"→", 125:"↓", 126:"↑",
        122:"F1", 120:"F2", 99:"F3", 118:"F4", 96:"F5", 97:"F6", 98:"F7", 100:"F8",
        101:"F9", 109:"F10", 103:"F11", 111:"F12", 105:"F13", 107:"F14", 113:"F15",
        106:"F16", 64:"F17", 79:"F18", 80:"F19", 90:"F20",
    ]

    init?(code: UInt32, modifiers: NSEvent.ModifierFlags) {
        self.code = code
        flags = modifiers.intersection(Self.allowed).rawValue
        guard isValid else { return nil }
    }

    init?(event: NSEvent) {
        guard event.type == .keyDown else { return nil }
        self.init(code: UInt32(event.keyCode), modifiers: event.modifierFlags)
    }

    var isValid: Bool {
        flags.nonzeroBitCount >= 2 && modifiers.isSubset(of: Self.allowed) && Self.labels[code] != nil
    }

    var display: String {
        let marks: [(NSEvent.ModifierFlags, String)] = [
            (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")
        ]
        return marks.filter { modifiers.contains($0.0) }.map(\.1).joined() + (Self.labels[code] ?? "")
    }

    var reserved: Bool {
        if modifiers == [.command, .option], let label = Self.labels[code],
           let digit = Int(label), (1...9).contains(digit) { return true }
        return ["⇧⌘A", "⇧⌘M", "⇧⌘B", "⇧⌘F", "⇧⌘P", "⇧⌘Z", "⇧⌘Q",
                "⌥⌘Esc", "⌃⌘Q", "⌃⌘F", "⌥⇧⌘Esc", "⌥⇧⌘Q"].contains(display)
    }
}

@MainActor protocol HotKeyRegistering: AnyObject {
    func register(id: Int, code: UInt32, modifiers: NSEvent.ModifierFlags) -> OSStatus
    func unregister(id: Int)
    func shutdown()
}
extension GlobalHotKeys: HotKeyRegistering {}

@MainActor @Observable final class ShortcutStore {
    private static let bindingsKey = "quick.bindings.v1"
    private static let favoritesKey = "quick.favorites.v1"
    private static let initial: [QuickAction: KeyChord] = [
        .tasks: KeyChord(code: UInt32(kVK_Escape), modifiers: [.control, .shift])!,
        .palette: KeyChord(code: UInt32(kVK_Space), modifiers: [.control, .shift])!,
    ]
    private let defaults: UserDefaults
    private var bindings: [QuickAction: KeyChord] = [:]
    private var favorites: [QuickAction] = []
    private var issues: [QuickAction: String] = [:]
    private(set) var recording: QuickAction?
    @ObservationIgnored private var driver: HotKeyRegistering?
    @ObservationIgnored var onChange: (() -> Void)?

    init(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.bindingsKey) {
            // Empty means deliberately unbound. Never register invalid stored key codes.
            let saved = (try? JSONDecoder().decode([String: KeyChord].self, from: data)) ?? [:]
            for action in QuickAction.allCases {
                if let key = saved[action.id], key.isValid, !key.reserved, !bindings.values.contains(key) {
                    bindings[action] = key
                }
            }
        } else {
            bindings = Self.initial
        }
        let initial: [QuickAction] = [.tasks, .memory, .ports, .xcode, .day]
        let saved = defaults.stringArray(forKey: Self.favoritesKey)?.compactMap(QuickAction.init(rawValue:)) ?? initial
        for item in saved where item != .palette && !favorites.contains(item) { favorites.append(item) }
    }

    func activate(_ driver: HotKeyRegistering) {
        shutdown()
        self.driver = driver
        registerBindings()
    }

    func shutdown() {
        driver?.shutdown()
        driver = nil
        recording = nil
    }

    func registeredAction(_ id: Int) -> QuickAction? {
        guard driver != nil, recording == nil else { return nil }
        return bindings.keys.first { $0.registrationID == id && issues[$0] == nil }
    }

    func binding(for action: QuickAction) -> KeyChord? { bindings[action] }
    func issue(for action: QuickAction) -> String? { issues[action] }
    func isFavorite(_ action: QuickAction) -> Bool { favorites.contains(action) }

    func toggleFavorite(_ action: QuickAction) {
        guard action != .palette else { return }
        if isFavorite(action) { favorites.removeAll { $0 == action } }
        else { favorites.insert(action, at: 0) }
        defaults.set(favorites.map(\.id), forKey: Self.favoritesKey)
    }

    var ordered: [QuickAction] {
        favorites + QuickAction.allCases.filter { $0 != .palette && !isFavorite($0) }
    }

    func results(for query: String) -> [QuickAction] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return ordered }
        let matches = ordered.filter { action in
            let text = [action.title, action.group, action.keywords, bindings[action]?.display ?? ""]
                .joined(separator: " ").lowercased()
            return words.allSatisfy { text.contains($0) }
        }
        let full = words.joined()
        return matches.sorted { $0.title.lowercased() == full && $1.title.lowercased() != full }
    }

    func startRecording(_ action: QuickAction) {
        driver?.shutdown()
        recording = action
    }

    func stopRecording() {
        guard recording != nil else { return }
        recording = nil
        registerBindings()
    }

    func set(_ key: KeyChord?, for action: QuickAction) -> String? {
        if let key {
            guard key.isValid, !key.reserved else { return "这个组合键已预留，请换一个。" }
            if let other = bindings.first(where: { $0.key != action && $0.value == key })?.key {
                return "\(key.display) 已用于「\(other.title)」，请换一个。"
            }
            if let error = register(key, for: action) { return error }
        } else {
            driver?.unregister(id: action.registrationID)
        }
        bindings[action] = key
        issues[action] = nil
        save()
        if recording != nil { stopRecording() } else { onChange?() }
        return nil
    }

    func restoreDefaults() {
        recording = nil
        driver?.shutdown()
        bindings = Self.initial
        save()
        registerBindings()
    }

    private func save() {
        let values = Dictionary(uniqueKeysWithValues: bindings.map { ($0.key.id, $0.value) })
        if let data = try? JSONEncoder().encode(values) { defaults.set(data, forKey: Self.bindingsKey) }
    }

    private func registerBindings() {
        issues = [:]
        for (action, key) in bindings { issues[action] = register(key, for: action) }
        onChange?()
    }

    private func register(_ key: KeyChord, for action: QuickAction) -> String? {
        guard let driver else { return nil }
        let status = driver.register(id: action.registrationID, code: key.code, modifiers: key.modifiers)
        if status == noErr { return nil }
        if status == eventHotKeyExistsErr { return "\(key.display) 已被系统或其他 App 占用，请换一个。" }
        return "\(key.display) 未能启用（\(status)），请换一个。"
    }
}
