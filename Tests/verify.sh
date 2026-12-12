#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
swiftc boringNotch/IslandPolicy.swift Tests/IslandPolicyTests.swift -o "$scratch/policy"
"$scratch/policy"
find boringNotch BoringNotchXPCHelper -name '*.swift' -print0 | xargs -0 swiftc -frontend -parse
project=boringNotch.xcodeproj/project.pbxproj
plutil -lint "$project" boringNotch/Info.plist boringNotch/boringNotch.entitlements BoringNotchXPCHelper/Info.plist
swiftc -swift-version 5 BoringNotchXPCHelper/*.swift -o "$scratch/BoringNotchXPCHelper"
for source in FloatingIsland IslandPolicy; do
  test "$(grep -Fc "$source.swift in Sources" "$project")" -eq 2
done
test "$(grep -Fc 'PRODUCT_BUNDLE_IDENTIFIER = local.floatingnotch.desktop;' "$project")" -eq 2
test "$(grep -Fc 'PRODUCT_BUNDLE_IDENTIFIER = local.floatingnotch.desktop.BoringNotchXPCHelper;' "$project")" -eq 2
grep -Fq 'local.floatingnotch.desktop.BoringNotchXPCHelper' boringNotch/XPCHelperClient/XPCHelperClient.swift
if grep -E 'SUFeedURL|startingUpdater: true|CheckForUpdatesView\(' boringNotch/Info.plist boringNotch/boringNotchApp.swift boringNotch/components/Settings/SettingsView.swift; then
  exit 1
fi
git diff --check
echo 'PASS: source parsing and project checks (not an application build)'
swiftc -swift-version 5 boringNotch/IslandPolicy.swift boringNotch/FloatingIsland.swift \
  Tests/Panel/*.swift -o "$scratch/panel"
"$scratch/panel"
swiftc -typecheck Tests/Profile.swift
swiftc -swift-version 5 -typecheck boringNotch/extensions/NSScreen+UUID.swift
