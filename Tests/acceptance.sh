#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
swiftc -swift-version 5 boringNotch/IslandPolicy.swift boringNotch/IslandArtwork.swift boringNotch/FloatingIsland.swift \
  boringNotch/extensions/NSScreen+UUID.swift Tests/Panel/Services.swift \
  Tests/Acceptance/RealScreenCheck.swift -o "$scratch/real-screen"
"$scratch/real-screen"
