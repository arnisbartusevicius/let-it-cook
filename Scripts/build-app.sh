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
staging=$(mktemp -d "$PWD/build/.bundle.XXXXXXXX")
trap 'rm -rf "$staging"' EXIT
bundle="$staging/Let It Cook.app"
mkdir -p "$bundle/Contents/"{MacOS,Resources}
cp Resources/Info.plist "$bundle/Contents/"
cp "$bin/LetItCook" "$bundle/Contents/MacOS/"
strip -x "$bundle/Contents/MacOS/LetItCook"

sdk=$(xcrun --sdk macosx --show-sdk-version)
if [[ ${sdk%%.*} -ge 26 ]] && xcrun --find actool >/dev/null 2>&1; then
    xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$bundle/Contents/Resources" \
        --platform macosx --minimum-deployment-target 14.0 --app-icon AppIcon \
        --standalone-icon-behavior all --output-partial-info-plist "$staging/icon.plist" \
        --output-format human-readable-text --warnings --errors
    plutil -insert CFBundleIconName -string AppIcon "$bundle/Contents/Info.plist"
else
    # Command Line Tools and older Xcode releases can still build a standard ICNS.
    swift Scripts/make-icon.swift "$bundle/Contents/Resources/AppIcon.icns"
fi

if [[ -n "${SIGNING_IDENTITY:-}" ]]; then
    codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" "$bundle"
else
    codesign --force --sign - "$bundle"
fi
codesign --verify --strict "$bundle"
if [[ -e "$app" ]]; then mv "$app" "$staging/old"; fi
mv "$bundle" "$app"
echo "Built $app"
