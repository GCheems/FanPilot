#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
workspace="$PWD"
identity="${FANPILOT_SIGNING_IDENTITY:-}"
if [[ -z "$identity" ]]; then
    identity="$(/usr/bin/security find-identity -v -p codesigning |
        /usr/bin/awk '/Apple Development:/ && !found { print $2; found = 1 }')"
fi
if [[ -z "$identity" || "$identity" == "-" ]]; then
    printf '%s\n' 'A valid Apple Development signing identity is required.' >&2
    exit 1
fi

./Packaging/swiftpm.sh build -c release
binaries="$(./Packaging/swiftpm.sh build -c release --show-bin-path)"
mkdir -p "$workspace/dist"
staging="$(mktemp -d "$workspace/dist/.build-app.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT

app="$staging/FanPilot.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Library/LaunchDaemons" "$app/Contents/Resources"
install -m 755 "$binaries/FanPilot" "$binaries/FanPilotHelper" "$app/Contents/MacOS/"
install -m 644 Packaging/Info.plist "$app/Contents/"
install -m 644 Packaging/com.fanpilot.local.helper.plist "$app/Contents/Library/LaunchDaemons/"
./Packaging/swiftpm.sh script Packaging/draw-icon.swift "$staging/FanPilot.iconset"
/usr/bin/iconutil -c icns "$staging/FanPilot.iconset" -o "$app/Contents/Resources/FanPilot.icns"
/usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string FanPilot' "$app/Contents/Info.plist"

/usr/bin/plutil -lint "$app/Contents/Info.plist" "$app/Contents/Library/LaunchDaemons/"*.plist
/usr/bin/codesign --force --sign "$identity" --identifier com.fanpilot.local.helper --options runtime --timestamp=none "$app/Contents/MacOS/FanPilotHelper"
/usr/bin/codesign --force --sign "$identity" --options runtime --timestamp=none "$app"
/usr/bin/codesign --verify --deep --strict "$app"

destination="$workspace/dist/FanPilot.app"
if [[ -e "$destination" ]]; then
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$destination/Contents/Info.plist")" == 'com.fanpilot.local' ]]
    mv "$destination" "$staging/Previous.app"
fi
if ! mv "$app" "$destination"; then
    if [[ -d "$staging/Previous.app" ]]; then mv "$staging/Previous.app" "$destination"; fi
    exit 1
fi
printf '%s\n' "$destination"
