#!/bin/bash
# Собирает Release, проверяет подпись и упаковывает приложение в dist/<имя>-<версия>.dmg.
#
# Без параметров подпись локальная (ad-hoc). Для раздачи без предупреждений macOS:
#   SIGN_IDENTITY="Developer ID Application: Имя (TEAMID)" NOTARY_PROFILE=профиль scripts/build-dmg.sh
set -euo pipefail
cd "$(dirname "$0")/.."

if [ -d /Applications/Xcode.app ]; then
    export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
fi
setting() { sed -n "s/^$1 = //p" Config/App.xcconfig; }
name=$(setting PRODUCT_NAME)
version=$(setting MARKETING_VERSION)
identity="${SIGN_IDENTITY:--}"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

signing=(CODE_SIGN_IDENTITY="$identity")
if [ "$identity" != "-" ]; then signing+=(OTHER_CODE_SIGN_FLAGS=--timestamp); fi

echo "Сборка $name $version…"
xcodebuild -project Drift.xcodeproj -scheme Drift -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$work/build" \
    "${signing[@]}" build -quiet </dev/null

app="$work/build/Build/Products/Release/$name.app"
codesign --verify --deep --strict "$app"

mkdir -p "$work/image" dist
ditto "$app" "$work/image/$name.app"
ln -s /Applications "$work/image/Applications"
dmg="dist/$name-$version.dmg"
hdiutil create -volname "$name" -srcfolder "$work/image" -fs HFS+ -format UDZO -ov -quiet "$dmg"

if [ "$identity" != "-" ]; then
    codesign --sign "$identity" --timestamp "$dmg"
    if [ -n "${NOTARY_PROFILE:-}" ]; then
        xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$dmg"
    fi
fi
hdiutil verify -quiet "$dmg"
echo "Готово: $dmg"
