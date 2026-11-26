#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
swift build --package-path ios
swiftc -typecheck -module-name ZhiXing ios/Sources/SyncCore/*.swift ios/Sources/ZhiXingApp/*.swift
swiftc -o "$output/SyncCoreChecks" ios/Sources/SyncCore/*.swift ios/Checks/SyncCoreChecks/Checks.swift
"$output/SyncCoreChecks"
plutil -lint ios/Config/Info.plist ios/ZhiXing.xcodeproj/project.pbxproj
