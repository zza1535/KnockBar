#!/bin/bash
# Opt-in, local-only test. No browser automation or system media commands.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d "${TMPDIR:-/tmp}/KnockBar-Web.XXXXXXXX")"
trap 'rm -rf -- "$tmp"' EXIT
trap 'exit 130' HUP INT TERM
app="$tmp/WebFixture.app"
mkdir -p "$app/Contents/MacOS" "$tmp/page" "$tmp/cache"
cat >"$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.knockbar.test.webfixture</string>
<key>CFBundleExecutable</key><string>WebFixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
cat >"$tmp/page/index.html" <<'HTML'
<!doctype html>
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; media-src file:; style-src 'unsafe-inline'">
<style>body { margin:0 } video { display:block; width:100vw; height:100vh }</style>
<video muted playsinline preload="auto" src="silent.mp4"></video>
HTML
xcrun swiftc -target "$(uname -m)-apple-macosx13.0" -swift-version 6 -module-cache-path "$tmp/cache" \
    Sources/{Gestures,ScriptPlayback,WebVideo}.swift Tests/WebKitVideoTests.swift \
    -o "$app/Contents/MacOS/WebFixture"
codesign --force --sign - --timestamp=none "$app"
"$app/Contents/MacOS/WebFixture" "$tmp/page/index.html"
