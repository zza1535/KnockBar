#!/bin/bash
# Opt-in integration test. Launch only the disposable, silent test player.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
tmp="$(mktemp -d "$PWD/.build/playback-tests.XXXXXXXX")"
pid=""
cleanup() {
    if [[ -n "$pid" ]]; then
        touch "$tmp/stop"
        wait "$pid" || true
    fi
    rm -rf -- "$tmp"
}
trap cleanup EXIT
trap 'exit 130' HUP INT TERM

app="$tmp/TestPlayer.app"
mkdir -p "$app/Contents/MacOS" "$tmp/cache"
cat >"$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.knockbar.test.player</string>
<key>CFBundleExecutable</key><string>TestPlayer</string>
<key>CFBundleName</key><string>KnockBar Silent Test</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST

target="$(uname -m)-apple-macosx13.0"
xcrun clang -target "$target" -fobjc-arc -fblocks Tests/Player.m \
    -framework AppKit -framework AVFoundation -framework MediaPlayer \
    -o "$app/Contents/MacOS/TestPlayer"
codesign --force --sign - --timestamp=none "$app"
xcrun clang -target "$target" -fobjc-arc -fblocks -c Sources/MediaBridge.m -o "$tmp/MediaBridge.o"
xcrun swiftc -target "$target" -swift-version 6 -module-cache-path "$tmp/cache" \
    -import-objc-header Sources/MediaBridge.h "$tmp/MediaBridge.o" \
    Sources/{Playback,ScriptPlayback,AudioActivity,VideoControls,WebVideo}.swift Tests/PlaybackTests.swift -o "$tmp/tests"

"$tmp/tests" --preflight || {
    status=$?
    if [[ "$status" == 77 ]]; then exit 0; fi
    exit "$status"
}
KNOCKBAR_PLAYER_STOP="$tmp/stop" "$app/Contents/MacOS/TestPlayer" >"$tmp/player.log" &
pid=$!
"$tmp/tests" "$pid" "$tmp/player.log"
