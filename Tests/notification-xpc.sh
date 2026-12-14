#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -r "$scratch"' EXIT
app="$scratch/FloatingNotchProbe.app"
service="$app/Contents/XPCServices/BoringNotchXPCHelper.xpc"
mkdir -p "$app/Contents/MacOS" "$service/Contents/MacOS"
swiftc -swift-version 5 BoringNotchXPCHelper/*.swift -o "$service/Contents/MacOS/BoringNotchXPCHelper"
swiftc -swift-version 5 Tests/BannerXPCCheck.swift BoringNotchXPCHelper/NotificationModels.swift \
  boringNotch/{NotificationCoordinator,NotificationQueue,extensions/NSScreen+UUID}.swift \
  boringNotch/XPCHelperClient/BoringNotchXPCHelperProtocol.swift -o "$app/Contents/MacOS/FloatingNotchProbe"
plutil -create xml1 "$app/Contents/Info.plist"
cp BoringNotchXPCHelper/Info.plist "$service/Contents/Info.plist"
configure() {
  local plist="$1/Contents/Info.plist"
  plutil -insert CFBundleIdentifier -string "$2" "$plist"
  plutil -insert CFBundleExecutable -string "$3" "$plist"
  plutil -insert CFBundlePackageType -string "$4" "$plist"
  plutil -insert CFBundleVersion -string 1 "$plist"
  codesign --force --sign - "$1"
}
configure "$service" local.floatingnotch.desktop.BoringNotchXPCHelper BoringNotchXPCHelper XPC!
configure "$app" local.floatingnotch.desktop FloatingNotchProbe APPL
"$app/Contents/MacOS/FloatingNotchProbe"
