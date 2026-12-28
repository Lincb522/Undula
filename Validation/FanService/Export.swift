import Foundation

// Only the command generator and value types are linked into this test.
@main enum Export {
    static func main() throws {
        let owner = getuid()
        precondition(owner > 0 && owner == geteuid())
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        for action in [FanService.Action.install, .start, .remove] {
            for invalid in [uid_t(0), uid_t.max] {
                precondition(FanService.script(for: action, source: url, owner: invalid) == nil)
            }
        }
        for invalid in [nil, URL(string: "https://example.invalid/a"), URL(fileURLWithPath: "/a\nb"),
                        URL(fileURLWithPath: "/a\rb")] as [URL?] {
            precondition(FanService.script(for: .install, source: invalid, owner: owner) == nil)
        }
        let scripts = [
            "install": FanService.script(for: .install, source: url, owner: owner)!,
            "start": FanService.script(for: .start, source: nil, owner: owner)!,
            "remove": FanService.script(for: .remove, source: nil, owner: owner)!,
            "authorization": FanService.authorizationScript,
            "expected": FanService.digest
        ]
        FileHandle.standardOutput.write(try JSONEncoder().encode(scripts))
    }
}
