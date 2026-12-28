#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

swift test
Scripts/build-app.sh --universal
app="Let It Cook.app"
for arch in arm64 x86_64; do
    lipo "build/$app/Contents/MacOS/LetItCook" -verify_arch "$arch"
done
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "build/$app/Contents/Info.plist")
name="let-it-cook-$version-macos-universal.dmg"

mkdir -p dist
staging=$(mktemp -d "$PWD/dist/.image.XXXXXXXX")
mounted=false
cleanup() {
    if $mounted; then hdiutil detach -quiet "$staging/mount" || return 1; fi
    rm -rf "$staging"
}
trap cleanup EXIT
mkdir "$staging/volume"
ditto --noextattr --noqtn "build/$app" "$staging/volume/$app"
ln -s /Applications "$staging/volume/Applications"
if xcrun --find SetFile >/dev/null 2>&1; then
    cp "build/$app/Contents/Resources/AppIcon.icns" "$staging/volume/.VolumeIcon.icns"
fi
hdiutil create -quiet -volname "Let It Cook" -srcfolder "$staging/volume" \
    -fs HFS+ -format UDRW "$staging/writable.dmg"
if [[ -f "$staging/volume/.VolumeIcon.icns" ]]; then
    # The volume root does not inherit the source folder's custom icon flag.
    mkdir "$staging/mount"
    hdiutil attach -quiet -nobrowse -mountpoint "$staging/mount" "$staging/writable.dmg"
    mounted=true
    xcrun SetFile -a C "$staging/mount"
    hdiutil detach -quiet "$staging/mount"
    mounted=false
fi
hdiutil convert -quiet "$staging/writable.dmg" -format UDZO -o "$staging/$name"
if [[ -n "${SIGNING_IDENTITY:-}" ]]; then
    codesign --timestamp --sign "$SIGNING_IDENTITY" "$staging/$name"
fi
hdiutil verify -quiet "$staging/$name"
mv -f "$staging/$name" dist/
(cd dist && shasum -a 256 "$name" > "$name.sha256")
echo "Created dist/$name and dist/$name.sha256"
