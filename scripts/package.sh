#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${1:-release}"
swift build -c "$configuration" --arch arm64
bin="$(swift build -c "$configuration" --arch arm64 --show-bin-path)"
mkdir -p .build/Vox.iconset dist
swift scripts/icon.swift .build/Vox.iconset
app="dist/Vox.app"
if [[ "$configuration" == debug ]]; then app=".build/Vox.app"; fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
executable="$app/Contents/MacOS/vox"
cp "$bin/vox" "$executable"
if [[ "$configuration" == release ]]; then
    # Strip the packaged copy before signing. Swift's debug map includes absolute paths.
    strip -S "$executable"
    if LC_ALL=C grep -aFq -e "/Users/" -e "$PWD/" "$executable"; then
        echo "Release executable contains a local build path." >&2
        exit 1
    else
        status=$?
        if [[ "$status" != 1 ]]; then exit "$status"; fi
    fi
fi
cp Resources/Info.plist "$app/Contents/"
cp LICENSE "$app/Contents/Resources/"
for loc in Resources/*.lproj; do
    if [[ -d "$loc" ]]; then cp -R "$loc" "$app/Contents/Resources/"; fi
done
iconutil --convert icns .build/Vox.iconset --output "$app/Contents/Resources/Vox.icns"
codesign --force --sign "${VOX_SIGN_IDENTITY:--}" --identifier se.zeekens.Vox "$app"
codesign --verify --strict "$app"
if [[ "$configuration" == release ]]; then
    ln -sfn Vox.app/Contents/MacOS/vox dist/vox
    ditto -c -k --norsrc --noextattr --keepParent "$app" dist/Vox-arm64.zip
fi
echo "$PWD/$app"
