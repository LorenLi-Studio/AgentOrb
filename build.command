#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export MACOSX_DEPLOYMENT_TARGET=14.0
arch="$(uname -m)"
case "$arch" in arm64|x86_64) ;; *) echo "Unsupported architecture";exit 1;; esac
mkdir -p build
app="$PWD/build/AgentOrb Monitor.app"
mkdir -p "$app/Contents/MacOS"
swiftc -O -target "$arch-apple-macos14.0" -module-cache-path "$PWD/build/swift-cache" widget/Monitor.swift -o "$app/Contents/MacOS/AgentOrbMonitor"
cp Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "Built: $app (local ad-hoc signature; not notarized)"
