#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

app="build/Let It Cook.app"
flags=(-c release -debug-info-format none)
if [[ "${1:-}" == --universal ]]; then
    flags+=(--arch arm64 --arch x86_64)
fi

swift build "${flags[@]}" --product LetItCook
bin=$(swift build "${flags[@]}" --show-bin-path)

mkdir -p build
staging=$(mktemp -d build/.bundle.XXXXXXXX)
trap 'rm -rf "$staging"' EXIT
bundle="$staging/Let It Cook.app"
mkdir -p "$bundle/Contents/"{MacOS,Resources}
cp Resources/Info.plist "$bundle/Contents/"
cp "$bin/LetItCook" "$bundle/Contents/MacOS/"
strip -x "$bundle/Contents/MacOS/LetItCook"
swift Scripts/make-icon.swift "$bundle/Contents/Resources/AppIcon.icns"

if [[ -n "${SIGNING_IDENTITY:-}" ]]; then
    codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" "$bundle"
else
    codesign --force --sign - "$bundle"
fi
codesign --verify --strict "$bundle"
if [[ -e "$app" ]]; then mv "$app" "$staging/old"; fi
mv "$bundle" "$app"
echo "Built $app"
