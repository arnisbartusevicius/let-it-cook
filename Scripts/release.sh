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
staging=$(mktemp -d dist/.image.XXXXXXXX)
trap 'rm -rf "$staging"' EXIT
mkdir "$staging/volume"
ditto --noextattr --noqtn "build/$app" "$staging/volume/$app"
ln -s /Applications "$staging/volume/Applications"
hdiutil create -quiet -volname "Let It Cook" -srcfolder "$staging/volume" \
    -fs HFS+ -format UDZO "$staging/$name"
if [[ -n "${SIGNING_IDENTITY:-}" ]]; then
    codesign --timestamp --sign "$SIGNING_IDENTITY" "$staging/$name"
fi
hdiutil verify -quiet "$staging/$name"
mv -f "$staging/$name" dist/
(cd dist && shasum -a 256 "$name" > "$name.sha256")
echo "Created dist/$name and dist/$name.sha256"
