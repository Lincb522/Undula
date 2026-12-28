#!/bin/bash
# Usage: bash make-dmg.sh path/to/Undula.app dist/Undula.dmg
# Build-only Python packages: ds_store==1.3.1 mac_alias==2.2.2
set -euo pipefail

die() { printf '%s\n' "$*" >&2; exit 1; }
[[ $# == 2 && $1 == *.app && $2 == *.dmg ]] || die "Usage: bash $0 application.app output.dmg"
app=$(cd "$1" && pwd -P)
name=${app##*/}
volume=${name%.app}
[[ -n $volume && $volume != .* && $volume != *:* ]] || die 'Invalid application name'
mkdir -p "$(dirname "$2")"
output=$(cd "$(dirname "$2")" && pwd -P)/$(basename "$2")
[[ ! -e $output && ! -L $output && $output != "$app/"* ]] || die 'Use a new path outside the application'
python3 -c 'import ds_store, mac_alias' || die 'Install ds_store==1.3.1 mac_alias==2.2.2 in a build environment'
codesign --verify --deep --strict "$app"
icon=$(plutil -extract CFBundleIconFile raw "$app/Contents/Info.plist")
[[ $icon == *.icns ]] || icon+=.icns
icon="$app/Contents/Resources/$icon"
[[ -f $icon ]] || die 'Missing app icon'

tmp=$(mktemp -d /private/tmp/UndulaDMG.XXXXXXXX)
mount="$tmp/volume"
cleanup() {
    if [[ -d $mount ]] && mountpoint_active; then
        hdiutil detach "$mount" -quiet || { printf 'Eject %s before removing %s\n' "$mount" "$tmp" >&2; return 1; }
    fi
    rm -rf "$tmp"
}
mountpoint_active() { [[ $(stat -f '%d' "$mount") != "$(stat -f '%d' "$tmp")" ]]; }
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
mkdir "$mount"
size=$(du -sk "$app" | awk '{print int($1/1024*1.25)+48}')
hdiutil create -quiet -size "${size}m" -fs HFS+ -layout NONE -volname "$volume" "$tmp/rw.dmg"
hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$mount" "$tmp/rw.dmg"
mountpoint_active || die 'Could not mount staging volume'
ditto --noextattr --noqtn --norsrc "$app" "$mount/$name"
ln -s /Applications "$mount/Applications"
cp -X "$icon" "$mount/.VolumeIcon.icns"
xcrun SetFile -a C "$mount"
mkdir "$mount/.background"

# Draw only the Finder backdrop. Both draggable icons are native Finder items.
xcrun swift - "$mount/.background/install.tiff" <<'SWIFT'
import AppKit

let size = NSSize(width: 540, height: 260)
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1080, pixelsHigh: 520,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
bitmap.size = size
let context = NSGraphicsContext(bitmapImageRep: bitmap)!
NSGraphicsContext.current = context
NSColor(srgbRed: 0.952, green: 0.956, blue: 0.96, alpha: 1).setFill()
NSRect(origin: .zero, size: size).fill()
NSColor.white.setFill()
for x in [146, 394] {
    NSBezierPath(roundedRect: NSRect(x: x - 87, y: 43, width: 174, height: 174),
                 xRadius: 32, yRadius: 32).fill()
}
NSColor(srgbRed: 0.13, green: 0.135, blue: 0.14, alpha: 1).setStroke()
let arrow = NSBezierPath()
arrow.lineWidth = 3.25
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
arrow.move(to: .init(x: 255, y: 130))
arrow.line(to: .init(x: 285, y: 130))
arrow.move(to: .init(x: 274, y: 141))
arrow.line(to: .init(x: 285, y: 130))
arrow.line(to: .init(x: 274, y: 119))
arrow.stroke()
context.flushGraphics()
try bitmap.tiffRepresentation(using: .lzw, factor: 1)!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
SWIFT

# No Finder automation. Replace the temporary mount path in the background alias.
python3 - "$mount" "$name" <<'PY'
from pathlib import Path
import sys
from ds_store import DSStore
from mac_alias import Alias

root = Path(sys.argv[1]).resolve()
background = Alias.for_file(str(root / '.background' / 'install.tiff'))
background.volume.posix_path = b'/Volumes/' + background.volume.name
with DSStore.open(str(root / '.DS_Store'), 'w+') as store:
    store['.']['bwsp'] = dict(WindowBounds='{{200, 160}, {540, 260}}', ShowStatusBar=False,
        ShowToolbar=False, ShowTabView=False, ShowSidebar=False, ShowPathbar=False,
        ContainerShowSidebar=False, SidebarWidth=0)
    store['.']['icvp'] = dict(viewOptionsVersion=1, gridOffsetX=0., gridOffsetY=0.,
        gridSpacing=100., iconSize=110., textSize=14., arrangeBy='none', labelOnBottom=True,
        showItemInfo=False, showIconPreview=True, backgroundType=2,
        backgroundImageAlias=background.to_bytes(), backgroundColorRed=1.,
        backgroundColorGreen=1., backgroundColorBlue=1.)
    store['.']['vSrn'] = ('long', 1)
    store['.']['vstl'] = ('type', b'icnv')
    store[sys.argv[2]]['Iloc'] = (146, 117)
    store['Applications']['Iloc'] = (394, 117)
PY
hdiutil detach "$mount" -quiet
hdiutil convert -quiet "$tmp/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$tmp/out.dmg"
hdiutil verify -quiet "$tmp/out.dmg"
mkdir -p "$mount"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount" "$tmp/out.dmg"
mountpoint_active || die 'Could not verify final volume'
[[ $(readlink "$mount/Applications") == /Applications ]] || die 'Bad Applications link'
codesign --verify --deep --strict "$mount/$name"
diff -qr "$app" "$mount/$name"
cmp "$icon" "$mount/.VolumeIcon.icns"
python3 - "$mount" "$name" <<'PY'
import sys
from pathlib import Path
from ds_store import DSStore
from mac_alias import Alias

root = Path(sys.argv[1])
metadata = root / '.DS_Store'
with DSStore.open(str(metadata), 'r') as store:
    assert store[sys.argv[2]]['Iloc'] == (146, 117)
    assert store['Applications']['Iloc'] == (394, 117)
    image = Alias.from_bytes(store['.']['icvp']['backgroundImageAlias'])
    assert image.target.cnid == (root / '.background/install.tiff').stat().st_ino
local = [b'/private/tmp/UndulaDMG.', b'/Build/Intermediates.noindex/Qifu.build/']
for private_dir in (Path.home(), Path.cwd()):
    if len(private_dir.parts) > 2:
        local.append((str(private_dir) + '/').encode())
for path in root.rglob('*'):
    if path.is_symlink() or not path.is_file():
        continue
    data = path.read_bytes()
    if any(term in data for term in local):
        raise SystemExit(f'Check local path in {path.relative_to(root)}')
PY
hdiutil detach "$mount" -quiet
mv -n "$tmp/out.dmg" "$output"
[[ ! -e $tmp/out.dmg ]] || die 'Output path is no longer available'
shasum -a 256 "$output"
