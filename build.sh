#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/cache
app="${KNOCKBAR_OUTPUT:-../轻叩.app}"
widget="$app/Contents/PlugIns/KnockControls.appex"
helper="$app/Contents/Helpers/轻叩手势.app"
identity="${KNOCKBAR_SIGNING_IDENTITY:--}"
toolchain="$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
xcode="$(xcodebuild -version | awk '/Build version/{print $3}')"
printf '%s\n' '["AppIntent","AppEnum","AppShortcutsProvider","AppIntentsPackage","_AssistantIntentsProvider","ExtensionPointDefining"]' > .build/ExtractProtocols.json
flags=(-swift-version 6 -module-cache-path .build/cache -O -whole-module-optimization)
compile_target() {
    local module="$1" min="$2" dest="$3" arch="$4"
    local -a code extra
    if [[ "$module" == KnockControls ]]; then
        code=("$PWD"/Controls/*.swift)
        extra=(-parse-as-library -application-extension -D WIDGET_TARGET
               -framework Foundation -Xlinker -e -Xlinker _NSExtensionMain)
    else
        code=("$PWD"/Sources/*.swift "$PWD"/Controls/GestureControlIntent.swift)
        xcrun clang -target "$arch-apple-macosx$min" -fobjc-arc -O -c Sources/MediaBridge.m -o ".build/MediaBridge-$arch.o"
        extra=(-D KNOCKBAR_APP -import-objc-header "$PWD/Sources/MediaBridge.h" "$PWD/.build/MediaBridge-$arch.o")
    fi
    if [[ "$arch" == arm64 ]]; then
        printf '%s\n' "${code[@]}" > ".build/$module.files"
        printf '%s\n' "$PWD/.build/$module.swiftconstvalues" > ".build/$module.const"
        extra+=(-emit-const-values-path ".build/$module.swiftconstvalues"
                -Xfrontend -const-gather-protocols-list -Xfrontend .build/ExtractProtocols.json)
    fi
    xcrun swiftc "${flags[@]}" -module-name "$module" -target "$arch-apple-macosx$min" \
        "${extra[@]}" "${code[@]}" -o ".build/$module-$arch"
}
bundle_target() {
    local module="$1" min="$2" dest="$3" info="$4"
    local id
    id="$(plutil -extract CFBundleIdentifier raw "$info")"
    compile_target "$module" "$min" "$dest" arm64 &
    local first=$!
    compile_target "$module" "$min" "$dest" x86_64 &
    local second=$!
    wait "$first"
    wait "$second"
    mkdir -p "$dest/Contents/"{MacOS,Resources}
    cp "$info" "$dest/Contents/Info.plist"
    xcrun lipo -create ".build/$module-arm64" ".build/$module-x86_64" -output "$dest/Contents/MacOS/$module"
    xcrun appintentsmetadataprocessor --output "$dest/Contents/Resources" --toolchain-dir "$toolchain" \
      --module-name "$module" --sdk-root "$sdk" --xcode-version "$xcode" --platform-family macOS \
      --deployment-target "$min" --target-triple "arm64-apple-macosx$min" \
      --source-file-list "$PWD/.build/$module.files" --swift-const-vals-list "$PWD/.build/$module.const" \
      --bundle-identifier "$id" --binary-file "$dest/Contents/MacOS/$module" --validate-assistant-intents --force
    grep -q 'ApplyGestureState' "$dest/Contents/Resources/Metadata.appintents/extract.actionsdata"
    plutil -lint "$dest/Contents/Info.plist"
}
bundle_target KnockControls 27.0 "$widget" Controls/Info.plist
xcrun nm -u "$widget/Contents/MacOS/KnockControls" | grep '_NSExtensionMain'
codesign --force --sign "$identity" --timestamp=none --entitlements Controls/Controls.entitlements "$widget"
mkdir -p "$helper/Contents/"{MacOS,Resources}
for arch in arm64 x86_64; do
    xcrun swiftc "${flags[@]}" -target "$arch-apple-macosx13.0" ToggleHelper/main.swift -o ".build/GestureSwitch-$arch"
done
xcrun lipo -create .build/GestureSwitch-{arm64,x86_64} -output "$helper/Contents/MacOS/GestureSwitch"
cp ToggleHelper/Info.plist "$helper/Contents/"
cp Resources/Knock.icns "$helper/Contents/Resources/"
codesign --force --sign "$identity" --timestamp=none "$helper"
bundle_target KnockBar 13.0 "$app" Info.plist
cp Resources/{Knock.icns,Acknowledgments.txt} "$app/Contents/Resources/"
codesign --force --sign "$identity" --timestamp=none "$app"
codesign --verify --deep --strict --verbose=2 "$app"
echo "已生成 $app"
