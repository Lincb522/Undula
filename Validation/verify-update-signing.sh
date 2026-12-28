#!/bin/bash
# Read-only. Use on the previous and replacement .app before installing.
set -euo pipefail
die() { printf '%s\n' "$*" >&2; exit 1; }
[[ $# -eq 2 ]] || die 'Usage: verify-update-signing.sh previous.app replacement.app'
export LC_ALL=C
for app in "$1" "$2"; do
    [[ -f "$app/Contents/Info.plist" ]] || die 'Expected an app bundle'
    [[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == 'local.qifu.monitor' ]] || die 'Unexpected app ID'
    /usr/bin/codesign --verify --deep --strict "$app" || die "Invalid signed bundle $app"
done
requirement() {
    local req
    req=$(/usr/bin/codesign --display -r- "$1" 2>&1 | /usr/bin/sed -nE 's/^(# )?designated => //p')
    [[ -n "$req" ]] || die "Cannot get designated requirement for $1"
    [[ "$req" != *cdhash* ]] || die "This version has a build-specific signing identity: $1"
    printf '%s' "$req"
}
for component in '' '/Contents/PlugIns/QifuActivity.appex' '/Contents/Helpers/QifuFanGuard'; do
    a=$1$component
    b=$2$component
    old=$(requirement "$a")
    new=$(requirement "$b")
    /usr/bin/codesign --verify --strict --test-requirement="=$old" "$b" || die "Replacement does not satisfy the previous requirement: $b"
    /usr/bin/codesign --verify --strict --test-requirement="=$new" "$a" || die "Previous version does not satisfy the new requirement: $a"
done
printf '%s\n' 'All three signing requirements are compatible. Check actual Files and Folders access separately.'
