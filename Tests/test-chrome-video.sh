#!/bin/bash
# Fresh, isolated headless Chrome. Only the generated silent MP4 and local HTML.
set -euo pipefail
cd "$(dirname "$0")/.."
chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
[[ -x "$chrome" ]] || { echo "SKIP: Google Chrome not installed"; exit 0; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/KnockBar-Chrome.XXXXXXXX")"
trap 'rm -rf -- "$tmp"' EXIT
trap 'exit 130' HUP INT TERM
mkdir -p "$tmp/page" "$tmp/profile" "$tmp/cache"
xcrun swiftc -target "$(uname -m)-apple-macosx13.0" -swift-version 6 -module-cache-path "$tmp/cache" \
    -D CHROME_FIXTURE Sources/{Gestures,ScriptPlayback,WebVideo}.swift \
    Tests/{WebKitVideoTests,ChromeVideoTests}.swift -o "$tmp/prepare"
"$tmp/prepare" "$tmp/page"
"$chrome" --headless --user-data-dir="$tmp/profile" --no-first-run --no-default-browser-check \
    --disable-sync --disable-background-networking --disable-component-update --mute-audio \
    --host-resolver-rules="MAP * ~NOTFOUND" --virtual-time-budget=60000 --dump-dom \
    "file://$tmp/page/index.html" >"$tmp/output"
sed -n '/<pre id="report">/,/<\/pre>/p' "$tmp/output" | sed -n "1,15p" | sed 's/<[^>]*>//g;s/\&gt;/>/g'
grep -q '^COMPLETE$' "$tmp/output" || { echo "FAIL: Chrome test incomplete"; exit 1; }
