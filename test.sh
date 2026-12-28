#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/cache
flags=(-swift-version 6 -module-cache-path .build/cache -target "$(uname -m)-apple-macosx13.0")
xcrun swiftc "${flags[@]}" -D TEST_FRAME_DECODER Sources/{Actuator,Gestures,Touchpad}.swift Tests/GestureTests.swift -o .build/gesture-tests
.build/gesture-tests
xcrun swiftc "${flags[@]}" Sources/Haptics.swift Tests/HapticsTests.swift -o .build/haptics-tests
.build/haptics-tests
xcrun clang -target "$(uname -m)-apple-macosx13.0" -fobjc-arc -c Sources/MediaBridge.m -o .build/MediaBridge-test.o
xcrun swiftc "${flags[@]}" -import-objc-header Sources/MediaBridge.h .build/MediaBridge-test.o \
    Sources/{AudioActivity,Playback,ScriptPlayback,VideoControls,WebVideo}.swift Tests/VideoPolicyTests.swift -o .build/video-policy-tests
.build/video-policy-tests
xcrun swiftc "${flags[@]}" Sources/{PermissionSystem,PermissionCenter}.swift Tests/PermissionTests.swift -o .build/permission-tests
.build/permission-tests
if [[ "${1:-}" == "--control" ]]; then
    probe=".build/WidgetTests.app"
    mkdir -p "$probe/Contents/MacOS"
    xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path .build/cache \
        -target "$(uname -m)-apple-macosx27" -application-extension -D WIDGET_TARGET \
        Controls/GestureControlIntent.swift Tests/WidgetTests.swift -o "$probe/Contents/MacOS/WidgetTests"
    plutil -create xml1 "$probe/Contents/Info.plist"
    plutil -insert CFBundleExecutable -string WidgetTests "$probe/Contents/Info.plist"
    plutil -insert CFBundlePackageType -string APPL "$probe/Contents/Info.plist"
    plutil -insert CFBundleIdentifier -string local.knockbar.test.widgetprobe "$probe/Contents/Info.plist"
    plutil -insert LSUIElement -bool true "$probe/Contents/Info.plist"
    codesign --force --sign - --entitlements Controls/Controls.entitlements "$probe"
    "$probe/Contents/MacOS/WidgetTests"
fi
if [[ "${1:-}" == "--hardware" ]]; then
    xcrun swiftc "${flags[@]}" Sources/Actions.swift Tests/Levels.swift -o .build/levels
    .build/levels
    # Exercise connection/reconnection, but only feed the deterministic test frames to Hub.
    xcrun swiftc "${flags[@]}" -D SIMULATED_MENU_INPUT -import-objc-header Sources/MediaBridge.h .build/MediaBridge-test.o Sources/{Actions,Actuator,AppDelegate,AudioActivity,Gauge,Gestures,Haptics,Hub,MainPanel,Overlay,PermissionCenter,PermissionPanel,PermissionSystem,Plate,Playback,ScriptPlayback,Touchpad,VideoControls,VideoSetup,WebVideo}.swift Controls/GestureControlIntent.swift Tests/MenuTests.swift -o .build/menu-tests
    .build/menu-tests
fi
