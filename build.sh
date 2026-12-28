#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
APP="${1:-../CineMate.app}"
MPV_PREFIX="${MPV_PREFIX:-$(brew --prefix mpv)}"
if [[ ! -f "$MPV_PREFIX/include/mpv/client.h" ]]; then
    echo 'Install mpv and FFmpeg first: brew install mpv ffmpeg' >&2
    exit 1
fi
BUILD_DIR="$(mktemp -d)"
trap 'rm -r "$BUILD_DIR"' EXIT
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/backend"
cp Info.plist "$APP/Contents/Info.plist"
cp backend/*.py "$APP/Contents/Resources/backend/"
if [[ -f resources/AppIcon.icns ]]; then cp resources/AppIcon.icns "$APP/Contents/Resources/"; fi
clang -O2 -mmacosx-version-min=14.0 -I"$MPV_PREFIX/include" -c playback/CMPlayback.c -o "$BUILD_DIR/CMPlayback.o"
swiftc -target "$(uname -m)-apple-macosx14.0" -swift-version 5 -O -parse-as-library CineMate.swift PlayerUI.swift AISettings.swift Playback.swift Library.swift WakeListener.swift "$BUILD_DIR/CMPlayback.o" \
    -import-objc-header playback/CMPlayback.h -L"$MPV_PREFIX/lib" -lmpv -o "$APP/Contents/MacOS/CineMate" \
    -framework SwiftUI -framework AppKit -framework AVFoundation -framework Speech -framework Security -framework OpenGL
codesign --force --sign - "$APP"
echo "Built $APP"
