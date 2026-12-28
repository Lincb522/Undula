/// Paths relative to the user's Library/Caches. Recognize file layouts, never a hash or extension alone.
enum RecognizedCache {
    static func matches(_ parts: [Substring]) -> Bool {
        switch parts.first {
        case "Google": chromeEntry(parts)
        case "com.apple.python": pythonBytecode(parts)
        default: false
        }
    }

    static func requiresChromeClosed(_ relative: String) -> Bool {
        relative.hasPrefix("Google/Chrome/")
            && chromeEntry(relative.split(separator: "/", omittingEmptySubsequences: false))
    }

    private static func chromeEntry(_ parts: [Substring]) -> Bool {
        guard parts.count == 6, parts[0] == "Google", parts[1] == "Chrome" else { return false }
        let profile = parts[2]
        if profile != "Default" {
            guard profile.hasPrefix("Profile ") else { return false }
            let number = profile.dropFirst("Profile ".count)
            guard !number.isEmpty, number.utf8.allSatisfy({ (48...57).contains($0) }) else { return false }
        }
        switch (parts[3], parts[4]) {
        case ("Cache", "Cache_Data"), ("Code Cache", "js"), ("Code Cache", "wasm"): break
        default: return false
        }
        let name = parts[5]
        guard name.utf8.count == 18, name.hasSuffix("_0") || name.hasSuffix("_1") else { return false }
        return name.utf8.prefix(16).allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }

    private static func pythonBytecode(_ parts: [Substring]) -> Bool {
        guard parts.count >= 3, let name = parts.last, name.hasSuffix(".pyc"),
              !parts.contains(where: { $0.isEmpty || $0.hasPrefix(".") }) else { return false }
        if parts[parts.count - 2] == "__pycache__" { return true }
        // An alternate pycache prefix mirrors the source path without the __pycache__ component.
        var stem = name.dropLast(4)
        if stem.hasSuffix(".opt-1") || stem.hasSuffix(".opt-2") { stem = stem.dropLast(6) }
        guard let dot = stem.lastIndex(of: "."), dot != stem.startIndex else { return false }
        let tag = stem[stem.index(after: dot)...]
        guard tag.hasPrefix("cpython-3") else { return false }
        let minor = tag.dropFirst("cpython-3".count)
        return minor == "9" || (minor.utf8.count == 2 && minor.first != "0"
            && minor.utf8.allSatisfy { (48...57).contains($0) })
    }
}
