#!/usr/bin/env bash
# Build a Developer ID signed macOS disk image from the current sources.
set -euo pipefail

if [[ $# -ne 1 ]]; then
    echo "Usage: $0 OUTPUT_DIRECTORY" >&2
    exit 2
fi
mkdir -p "$1"
output="$(cd "$1" && pwd)"
apple_dir="$(cd "$(dirname "$0")/.." && pwd)"
cd "$apple_dir"
identity="${LIGHTDB_SIGN_IDENTITY:-Developer ID Application: Nanjing Zhijian Technology Co.,Ltd. (2YWTP3P62D)}"
team="${LIGHTDB_TEAM_ID:-2YWTP3P62D}"
archs="${LIGHTDB_ARCHS:-arm64 x86_64}"
derived="${LIGHTDB_DERIVED_DATA:-$apple_dir/build/LightDB}"
if ! security find-identity -v -p codesigning | grep -F "$identity" >/dev/null; then
    echo "Signing identity unavailable in the active keychain: $identity" >&2
    exit 1
fi
scripts/generate-project.sh macos
args=(-project TablePro.xcodeproj -scheme TablePro -configuration Release -destination 'generic/platform=macOS'
    -derivedDataPath "$derived" -skipPackagePluginValidation ONLY_ACTIVE_ARCH=NO "ARCHS=$archs"
    CODE_SIGN_STYLE=Manual "DEVELOPMENT_TEAM=$team" "CODE_SIGN_IDENTITY=$identity"
    ENABLE_HARDENED_RUNTIME=YES OTHER_CODE_SIGN_FLAGS=--timestamp)
if [[ -n "${LIGHTDB_JOBS:-}" ]]; then
    args+=(-jobs "$LIGHTDB_JOBS")
fi
if [[ -n "${LIGHTDB_SOURCE_PACKAGES:-}" ]]; then
    args+=(-clonedSourcePackagesDirPath "$LIGHTDB_SOURCE_PACKAGES")
fi
xcodebuild "${args[@]}" build
app="$derived/Build/Products/Release/LightDB.app"
codesign --verify --deep --strict "$app"
metadata="$(codesign -dvvv "$app" 2>&1)"
grep -Fqx "Authority=$identity" <<< "$metadata"
grep -Fqx "TeamIdentifier=$team" <<< "$metadata"
grep -Fqx 'Identifier=com.zw.lightDB' <<< "$metadata"
grep -q '^Timestamp=' <<< "$metadata"
for arch in $archs; do
    lipo "$app/Contents/MacOS/LightDB" -verify_arch "$arch"
done
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
if [[ "$archs" == "arm64 x86_64" || "$archs" == "x86_64 arm64" ]]; then
    suffix=universal
else
    suffix="${archs// /-}"
fi
name="LightDB-$version-macOS-$suffix.dmg"
scratch="$(mktemp -d "$output/.packaging.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/image"
ditto "$app" "$scratch/image/LightDB.app"
ln -s /Applications "$scratch/image/Applications"
hdiutil create -fs HFS+ -format UDZO -volname LightDB -srcfolder "$scratch/image" "$scratch/$name"
codesign --sign "$identity" --timestamp "$scratch/$name"
codesign --verify --strict "$scratch/$name"
hdiutil verify "$scratch/$name"
mv -f "$scratch/$name" "$output/$name"
shasum -a 256 "$output/$name"
