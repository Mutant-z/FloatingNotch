#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if ! xcodebuild -version; then
  echo 'Install Xcode and set DEVELOPER_DIR to its Contents/Developer directory.' >&2
  exit 2
fi
config=${1:-Debug}
case "$config" in
  Debug|Release) ;;
  *) echo 'Expected Debug or Release' >&2; exit 2 ;;
esac
derived="${FLOATING_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/FloatingNotch-Local}"
xcodebuild -project boringNotch.xcodeproj -scheme boringNotch \
  -configuration "$config" -destination 'platform=macOS' -derivedDataPath "$derived" \
  -onlyUsePackageVersionsFromResolvedFile build
app="$derived/Build/Products/$config/FloatingNotch.app"
helper="$app/Contents/XPCServices/BoringNotchXPCHelper.xpc"
id=local.floatingnotch.desktop
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = "$id"
test "$(plutil -extract CFBundleIdentifier raw "$helper/Contents/Info.plist")" = "$id.BoringNotchXPCHelper"
if plutil -extract SUFeedURL raw "$app/Contents/Info.plist" >/dev/null 2>&1; then
  echo 'Unexpected upstream update feed' >&2
  exit 1
fi
codesign --verify --strict --verbose=2 "$helper"
codesign --verify --deep --strict --verbose=2 "$app"
echo "Local build verified: $app"
