#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
app="$temp/stage/PowNin.app"
exe="$app/Contents/MacOS/PowNin"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$temp/fixture/node_modules"
cp -X Info.plist "$app/Contents/"
cp -X Resources/* "$app/Contents/Resources/"
ln -s /Applications "$temp/stage/Applications"
clang -mmacosx-version-min=14.0 -O2 -fblocks -c Fast.c -o "$temp/fast.o"
swiftc -import-objc-header Fast.h "$temp/fast.o" -parse-as-library -target "$(uname -m)-apple-macosx14.0" -module-cache-path "${TMPDIR:-/tmp}/PowNinSwiftCache" PowNin.swift Appearance.swift Status.swift Applications.swift Deep.swift Discovery.swift Analyzer.swift SmartBin.swift Updates.swift -o "$exe"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
cd "$temp"
printf '%0123d' 0 > fixture/node_modules/a
cp fixture/node_modules/a fixture/copy
printf '%0123d' 1 > fixture/different
touch fixture/example.dmg
ln -s missing fixture/broken
"$exe" --test
if [[ "${POWNIN_DEEP:-0}" == 1 ]]; then "$exe" --deep-check; fi
if [[ "${POWNIN_MEASURE:-0}" == 1 ]]; then "$exe" --app-check; fi
hdiutil makehybrid -hfs -hfs-volume-name PowNin -o "$temp/raw.dmg" "$temp/stage"
hdiutil convert "$temp/raw.dmg" -format UDZO -o "$temp/PowNin-${version}.dmg" >/dev/null
hdiutil verify "$temp/PowNin-${version}.dmg"
cd - >/dev/null
cp "$temp/PowNin-${version}.dmg" ./PowNin-${version}.dmg
