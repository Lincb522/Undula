#!/usr/bin/env python3
"""On macOS, test the Swift-generated installer in a disposable tree with fake data.

No application bundle, real vendor tool, device reader, authorizer or service runs.
The generated shell is redirected before execution and additionally sandboxed.
"""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

PROJECT = Path(__file__).resolve().parents[1]
FANS = PROJECT / "App/Fans"
TEST = PROJECT / "Validation/FanService"
PAYLOAD = b"Undula fixture data. Not executable.\n"
MOCKS = ["/usr/bin/stat", "/usr/sbin/chown", "/usr/bin/codesign", "/bin/launchctl", "/bin/ln"]


def export(tmp, source):
    # Compile the production generator, excluding authorization and device code.
    swift = (FANS / "FanService.swift").read_text()
    bridge = (FANS / "FanControl.swift").read_text()
    constants = re.findall(r'^    static let (?:tool|label|socketPath) = "[^"]+"$', bridge, re.M)
    assert len(constants) == 3
    generator = swift[:swift.index("    static func run(")]
    prompt = re.search(r'    static let authorizationScript = """.*?"""', swift, re.S).group()
    program = generator + prompt + "\n}\nenum FanBridge {\n" + "\n".join(constants) + "\n}\n"
    assert "osascript" not in program and "Process()" not in program
    (tmp / "Generator.swift").write_text(program)
    subprocess.run(["/usr/bin/xcrun", "swiftc", "-swift-version", "5",
                    "Generator.swift", TEST / "Export.swift", "-o", "export"], cwd=tmp, check=True)
    scripts = json.loads(subprocess.check_output([tmp / "export", source], cwd=tmp))
    # Syntax-check the AppleScript only. Never invoke osascript.
    subprocess.run(["/usr/bin/osacompile", "-o", tmp / "check.scpt", "-e", scripts.pop("authorization")],
                   check=True, cwd=tmp)
    return scripts


def redirect(script, tmp, expected):
    assert re.fullmatch(r"/private/tmp/undula-qa-[A-Za-z0-9_-]+", str(tmp))
    assert re.fullmatch("[0-9a-f]{64}", expected)
    assert script.count("expected='" + expected + "'") == 1
    script = script.replace(expected, hashlib.sha256(PAYLOAD).hexdigest())
    script = script.replace("cd /\n", f"cd {tmp}\n")
    script = re.sub(r"/usr(?= |/local)|/Library|/var/run", lambda m: str(tmp) + m[0], script)
    for cmd in MOCKS:
        script = script.replace(cmd, str(tmp / "mock" / Path(cmd).name))
    stripped = script.replace(str(tmp), "@")
    assert all(p not in stripped for p in MOCKS + ["osascript", "sudo", "cd /\n"])
    assert not re.search(r"(?<!@)/(usr/local|Library|var/run)", stripped)
    for name in ["tool", "config", "socket"]:
        assert f"{name}='@/" in stripped
    if "stage=" in stripped:
        assert "mktemp -d @/usr/local/bin/" in stripped and "src='@/" in stripped
    return script


def exercise(tmp):
    tool = tmp / "usr/local/bin/macfanpro"
    config = tmp / "Library/LaunchDaemons/io.github.macfanpro.daemon.plist"
    sock = tmp / "var/run/macfanpro.sock"
    events = tmp / "events"
    loaded = tmp / "loaded"
    src = tmp / "Undula's test component.bin"
    for path in [tmp / "usr", config.parent, sock.parent, tmp / "mock"]:
        path.mkdir(parents=True)
    for path in MOCKS:
        fake = tmp / "mock" / Path(path).name
        fake.write_bytes((TEST / "mock.sh").read_bytes())
        fake.chmod(0o700)
    scripts = export(tmp, src)
    expected = scripts.pop("expected")
    commands = {k: redirect(v, tmp, expected) for k, v in scripts.items()}
    profile = f'''(version 1)
        (allow default)
        (deny network*)
        (deny file-write*)
        (allow file-write* (subpath "{tmp}") (literal "/dev/null"))
        (deny process-exec (literal "/bin/launchctl") (literal "/usr/bin/osascript")
              (literal "/usr/bin/sudo") (literal "/usr/sbin/chown") (literal "{tool}")
              (subpath "{tmp}/usr") (subpath "{tmp}/Library") (literal "{src}"))'''
    count = 0

    def run(action, status=0, fault=""):
        nonlocal count
        events.write_text("")
        env = dict(ROOT=str(tmp), TOOL=str(tool), CONFIG=str(config), TMPDIR=str(tmp),
                   PATH="/usr/bin:/bin:/usr/sbin:/sbin", FAULT=fault, HOME=str(tmp), LC_ALL="C")
        result = subprocess.run(["/usr/bin/sandbox-exec", "-p", profile, "/bin/sh", "-c", commands[action]],
                                env=env, cwd=tmp, capture_output=True, text=True, timeout=10)
        assert result.returncode == status, (action, fault, status, result.returncode, result.stderr)
        assert not list(tool.parent.glob(".undula.*"))
        count += 1
        return events.read_text().splitlines()

    src.write_bytes(PAYLOAD)
    assert run("install") == ["print", "bootstrap"]
    assert tool.read_bytes() == PAYLOAD and tool.stat().st_mode & 0o777 == 0o755
    assert config.stat().st_mode & 0o777 == 0o644
    original = config.read_bytes()
    plist = plistlib.loads(original)
    assert plist["ProgramArguments"] == ["/usr/local/bin/macfanpro", "daemon", "--owner-uid", str(os.getuid())]
    assert plist["Label"] == "io.github.macfanpro.daemon" and plist["KeepAlive"] and plist["RunAtLoad"]
    assert run("install", 73) == []
    assert run("start") == ["print", "kickstart"]
    run("start", 74, "kickstart")
    loaded.unlink()
    sock.symlink_to(tmp / "missing")
    run("start", 73)
    sock.unlink()
    assert run("start") == ["print", "bootstrap"]
    for action in ["remove", "start"]:
        assert run(action, 71, "owner") == []
        for data in [b"foreign", original.replace(f"<string>{os.getuid()}</string>".encode(), b"<string>99</string>")]:
            assert original != data
            config.write_bytes(data)
            assert run(action, 73) == [] and config.read_bytes() == data
        config.write_bytes(original)
        tool.write_bytes(b"foreign")
        assert run(action, 72) == [] and tool.read_bytes() == b"foreign"
        tool.write_bytes(PAYLOAD)
    for failure in ["bootout", "busy"]:
        run("remove", 75, failure)
        assert config.read_bytes() == original and tool.read_bytes() == PAYLOAD
    run("remove", 73, "replaced")
    assert config.read_bytes() == b"foreign\n" and tool.exists()
    config.write_bytes(original)
    run("start")
    assert run("remove") == ["print", "bootout", "print"]
    assert not any(f.exists() for f in [tool, config, loaded])

    src.write_bytes(b"bad")
    run("install", 72)
    src.unlink()
    src.symlink_to(events)
    run("install", 72)
    src.unlink()
    src.write_bytes(PAYLOAD)
    run("install", 72, "signature")
    tool.parent.chmod(0o775)
    run("install", 71)
    tool.parent.chmod(0o755)
    for existing in [tool, config, sock, loaded]:
        existing.write_bytes(b"foreign")
        run("install", 73)
        assert existing.read_bytes() == b"foreign"
        existing.unlink()
    for failure in ["bootstrap", "race", "conflict", "swapped"]:
        run("install", 73 if failure == "conflict" else 74, failure)
        assert not tool.exists()
        if failure == "race":
            assert loaded.read_bytes() == b"foreign\n"
            loaded.unlink()
        if failure in ("conflict", "swapped"):
            assert config.read_bytes() == b"foreign\n"
            config.unlink()
        assert not config.exists()
    print(f"PASS {count} simulated service commands, generator validation and AppleScript syntax")


if __name__ == "__main__":
    if sys.platform != "darwin" or not __debug__ or not os.getuid() or os.getuid() != os.geteuid():
        raise SystemExit("Requires macOS and nonprivileged Python with assertions enabled.")
    with tempfile.TemporaryDirectory(prefix="undula-qa-", dir="/private/tmp") as directory:
        exercise(Path(directory))
