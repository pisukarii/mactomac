#!/bin/bash
# MacToMac の2つのアプリをビルドして build/ に .app を作る
#   build/MacToMac.app          … MacBook Pro 用(送信)
#   build/MacToMac Display.app  … iMac 用(受信・Intel/Apple Silicon 両対応)
set -euo pipefail
cd "$(dirname "$0")"

OUT=build
VERSION=0.1.0
mkdir -p "$OUT"

echo "▶ 送信アプリ(arm64)をビルド"
swift build -c release --product MacToMacSender --arch arm64
SENDER_BIN="$(swift build -c release --product MacToMacSender --arch arm64 --show-bin-path)/MacToMacSender"

echo "▶ 受信アプリ(Universal: Intel + Apple Silicon)をビルド"
swift build -c release --product MacToMacDisplay --arch arm64 --arch x86_64
DISPLAY_BIN="$(swift build -c release --product MacToMacDisplay --arch arm64 --arch x86_64 --show-bin-path)/MacToMacDisplay"

make_app() {
    local name="$1" exe="$2" bin="$3" bundle_id="$4" desc="$5"
    local app="$OUT/$name.app"
    rm -rf "$app"
    mkdir -p "$app/Contents/MacOS"
    cp "$bin" "$app/Contents/MacOS/$exe"
    cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$bundle_id</string>
    <key>CFBundleName</key><string>$name</string>
    <key>CFBundleDisplayName</key><string>$name</string>
    <key>CFBundleExecutable</key><string>$exe</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSBonjourServices</key><array><string>_mactomac._tcp</string></array>
    <key>NSLocalNetworkUsageDescription</key><string>$desc</string>
</dict>
</plist>
PLIST
    codesign --force --sign - "$app" >/dev/null
    echo "  ✓ $app"
}

make_app "MacToMac" "MacToMac" "$SENDER_BIN" \
    "local.mactomac.sender" "iMacを見つけて画面を送るために使います"
make_app "MacToMac Display" "MacToMacDisplay" "$DISPLAY_BIN" \
    "local.mactomac.display" "MacBookからの画面を受け取るために使います"

# iMac に送りやすいよう zip も作る
rm -f "$OUT/MacToMac Display.zip"
(cd "$OUT" && ditto -c -k --keepParent "MacToMac Display.app" "MacToMac Display.zip")
echo "  ✓ $OUT/MacToMac Display.zip(これを iMac に AirDrop)"
echo "完了"
