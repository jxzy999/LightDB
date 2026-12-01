#!/usr/bin/env bash
set -euo pipefail

bundle="${1:?Usage: verify-arm64-bundle.sh BUNDLE}"
executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$bundle/Contents/Info.plist")"
lipo "$bundle/Contents/MacOS/$executable" -verify_arch arm64

while IFS= read -r -d '' file; do
    archs="$(lipo -archs "$file" 2>/dev/null)" || continue
    if [[ "$archs" != arm64 ]]; then
        echo "Expected arm64, found $archs: $file" >&2
        exit 1
    fi
done < <(find "$bundle/Contents" -type f -print0)
