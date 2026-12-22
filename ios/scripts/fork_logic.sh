#!/bin/bash
# Fork CI: copy the alarm's pure files into a package of their own and test it.
# They must stay plain Foundation: no string catalog, no Apple framework, nothing else from the Kit.
set -euo pipefail
OUT=${1:?where to build}
KIT="$(cd "$(dirname "$0")/../OpenCircuitKit" && pwd)"
mkdir -p "$OUT/Sources/OpenCircuitKit" "$OUT/Tests/OpenCircuitKitTests/Fixtures"
cp "$KIT"/Sources/OpenCircuitKit/{WakeMoment,SmartWake}*.swift "$OUT/Sources/OpenCircuitKit/" 2>/dev/null || true
cp "$KIT"/Tests/OpenCircuitKitTests/{WakeMoment,SmartWake}*Tests.swift "$OUT/Tests/OpenCircuitKitTests/" 2>/dev/null || true
cp "$KIT"/Tests/OpenCircuitKitTests/Fixtures/wake-moment-*.json "$OUT/Tests/OpenCircuitKitTests/Fixtures/"
cat > "$OUT/Package.swift" <<'SWIFT'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "AlarmLogic", targets: [
    .target(name: "OpenCircuitKit"),
    .testTarget(name: "OpenCircuitKitTests", dependencies: ["OpenCircuitKit"], resources: [.process("Fixtures")]),
])
SWIFT
swift --version
cd "$OUT" && ls Sources/* Tests/* && swift test --parallel 2>&1 | tail -n 60
