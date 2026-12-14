#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
swiftc boringNotch/IslandPolicy.swift Tests/IslandPolicyTests.swift -o "$scratch/policy"
"$scratch/policy"
swiftc BoringNotchXPCHelper/{NotificationModels,NotificationBannerObserver}.swift \
  boringNotch/NotificationQueue.swift Tests/NotificationTests.swift -o "$scratch/notifications"
"$scratch/notifications"
find boringNotch BoringNotchXPCHelper -name '*.swift' -print0 | xargs -0 swiftc -frontend -parse
project=boringNotch.xcodeproj/project.pbxproj
plutil -lint "$project" boringNotch/Info.plist boringNotch/boringNotch.entitlements BoringNotchXPCHelper/Info.plist
swiftc -swift-version 5 BoringNotchXPCHelper/*.swift -o "$scratch/BoringNotchXPCHelper"
for source in IslandArtwork FloatingIsland IslandPolicy NotificationModels NotificationCoordinator NotificationQueue NotificationSettings IslandNotificationView; do
  test "$(grep -Fc "$source.swift in Sources" "$project")" -eq 2
done
test "$(grep -Fc 'PRODUCT_BUNDLE_IDENTIFIER = local.floatingnotch.desktop;' "$project")" -eq 2
test "$(grep -Fc 'PRODUCT_BUNDLE_IDENTIFIER = local.floatingnotch.desktop.BoringNotchXPCHelper;' "$project")" -eq 2
grep -Fq 'local.floatingnotch.desktop.BoringNotchXPCHelper' boringNotch/XPCHelperClient/XPCHelperClient.swift
if grep -R -n -E --include='*.swift' 'import (Sparkle|LaunchAtLogin)|SPUStandardUpdaterController|CheckForUpdatesView\(' boringNotch; then
  echo 'Upstream updater code is still referenced' >&2
  exit 1
fi
if grep -E 'SUFeedURL|startingUpdater: true' boringNotch/Info.plist boringNotch/boringNotchApp.swift; then
  exit 1
fi
if grep -E 'LaunchAtLogin in Frameworks|productName = Sparkle|XCRemoteSwiftPackageReference "Sparkle"|SoftwareUpdater.swift|spks|spki' \
  "$project" boringNotch/boringNotch.entitlements; then
  echo 'Upstream updater package or entitlement is still present' >&2
  exit 1
fi
git diff --check
echo 'PASS: source parsing and project checks (not an application build)'
target="$(uname -m)-apple-macosx14.0"
notifications=(BoringNotchXPCHelper/NotificationModels.swift boringNotch/{NotificationQueue,NotificationCoordinator,NotificationSettings,IslandNotificationView}.swift)
for module in Defaults MacroVisionKit; do
  swiftc -target "$target" -parse-as-library -module-name "$module" -emit-module -emit-object \
    -emit-module-path "$scratch/$module.swiftmodule" "Tests/Detector/$module.swift" -o "$scratch/$module.o"
done
swiftc -O -swift-version 5 -target "$target" -I "$scratch" "$scratch/Defaults.o" "$scratch/MacroVisionKit.o" \
  boringNotch/observers/FullscreenMediaDetection.swift \
  boringNotch/IslandPolicy.swift boringNotch/IslandArtwork.swift boringNotch/FloatingIsland.swift \
  "${notifications[@]}" Tests/Panel/*.swift -o "$scratch/panel"
"$scratch/panel"
swiftc -swift-version 5 -typecheck boringNotch/IslandPolicy.swift boringNotch/IslandArtwork.swift boringNotch/FloatingIsland.swift \
  "${notifications[@]}" boringNotch/extensions/NSScreen+UUID.swift Tests/Panel/Services.swift Tests/Acceptance/RealScreenCheck.swift
swiftc -typecheck Tests/Profile.swift
swiftc -swift-version 5 -typecheck boringNotch/extensions/NSScreen+UUID.swift
