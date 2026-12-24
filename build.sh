#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
APP="${1:-../CineMate.app}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/backend"
cp Info.plist "$APP/Contents/Info.plist"
cp backend/*.py "$APP/Contents/Resources/backend/"
swiftc -swift-version 5 -O -parse-as-library CineMate.swift AISettings.swift -o "$APP/Contents/MacOS/CineMate" -framework SwiftUI -framework AppKit -framework AVFoundation -framework Speech -framework AVKit -framework Security
codesign --force --sign - "$APP"
echo "Built $APP"
