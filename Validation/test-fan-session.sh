#!/bin/bash
# Test real parent/child lifetime against an in-process substitute for every device I/O method.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/qifu-fans.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
app="$scratch/QA.app/Contents"
mkdir -p "$app/MacOS" "$app/Helpers"
fixture=Validation/FanSession/TestDoubles.swift
xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 FanGuard/Guard.swift "$fixture" -o "$app/Helpers/QifuFanGuard"
xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 App/Fans/FanCenter.swift "$fixture" Validation/FanSession/TestParent.swift -o "$app/MacOS/QA"
pids=()
for mode in normal thermal crash timeout missing owner conflict no-temperature hidden late-thermal late-conflict \
    continuous continuous-crash continuous-timeout continuous-thermal; do
    (
        log="$scratch/$mode.log"
        : > "$log"
        FANS_FAKE_TEST="$mode" FANS_FAKE_LOG="$log" "$app/MacOS/QA" > "$scratch/$mode.out"
        case "$mode" in
            missing|owner|conflict|no-temperature|hidden|late-thermal|late-conflict)
                [[ ! -s "$log" ]] || { echo "UNEXPECTED command in $mode" >&2; exit 1; }
                echo "PASS $mode"
                exit 0
                ;;
        esac
        for _ in {1..30}; do
            if grep -qx release "$log"; then break; fi
            sleep 0.1
        done
        if [[ "$(head -1 "$log")" != set || "$(tail -1 "$log")" != release ||
              "$(grep -c '^set$' "$log")" != 1 || "$(grep -c '^release$' "$log")" != 1 ]]; then
            cat "$scratch/$mode.out" "$log" >&2
            echo "FAIL $mode" >&2
            exit 1
        fi
        case "$mode" in
            thermal|continuous-thermal) ;;
            *) [[ "$(grep -c '^heartbeat$' "$log")" -ge 2 ]] || { echo "NO HEARTBEAT in $mode" >&2; exit 1; } ;;
        esac
        echo "PASS $mode"
    ) &
    pids+=("$!")
done
failed=0
for p in "${pids[@]}"; do wait "$p" || failed=1; done
exit "$failed"
