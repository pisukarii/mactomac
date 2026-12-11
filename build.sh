#!/bin/bash
# MacToMac の2つのアプリをビルドして build/ に .app を作る
#   build/MacToMac.app          … MacBook Pro 用(送信)
#   build/MacToMac Display.app  … iMac 用(受信・Intel/Apple Silicon 両対応)
set -euo pipefail
cd "$(dirname "$0")"

OUT=build
VERSION=0.1.2
mkdir -p "$OUT"

# 署名: キーチェーンに「MacToMac Self-Signed」証明書があればそれで署名する。
# 同じ証明書で署名すると、作り直しても macOS が同じアプリと見なし、
# 画面収録・アクセシビリティなどの許可が引き継がれる。無ければ ad-hoc 署名。
SIGN_NAME="${SIGN_NAME:-MacToMac Self-Signed}"
SIGN_ID=$(security find-identity -p codesigning 2>/dev/null | grep "\"$SIGN_NAME\"" | head -1 | awk '{print $2}')
if [ -n "$SIGN_ID" ]; then
    echo "▶ 署名: $SIGN_NAME ($SIGN_ID)"
else
    SIGN_ID="-"
    echo "▶ 署名: ad-hoc(作り直すたびに許可のやり直しが必要)"
fi

echo "▶ 送信アプリ(arm64)をビルド"
swift build -c release --product MacToMacSender --arch arm64
SENDER_BIN="$(swift build -c release --product MacToMacSender --arch arm64 --show-bin-path)/MacToMacSender"

echo "▶ 受信アプリ(Universal: Intel + Apple Silicon)をビルド"
swift build -c release --product MacToMacDisplay --arch arm64 --arch x86_64
DISPLAY_BIN="$(swift build -c release --product MacToMacDisplay --arch arm64 --arch x86_64 --show-bin-path)/MacToMacDisplay"

# Resources/icons/<TX|RX>.png(1024px)から .icns を作る
make_icns() {
    local png="$1" out="$2"
    local set="$(mktemp -d)/AppIcon.iconset"
    mkdir -p "$set"
    for s in 16 32 128 256 512; do
        sips -z $s $s "$png" --out "$set/icon_${s}x${s}.png" >/dev/null
        sips -z $((s*2)) $((s*2)) "$png" --out "$set/icon_${s}x${s}@2x.png" >/dev/null
    done
    iconutil -c icns "$set" -o "$out"
    rm -rf "$(dirname "$set")"
}

make_app() {
    local name="$1" exe="$2" bin="$3" bundle_id="$4" desc="$5" icon="$6"
    local app="$OUT/$name.app"
    rm -rf "$app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    cp "$bin" "$app/Contents/MacOS/$exe"
    make_icns "Resources/icons/$icon.png" "$app/Contents/Resources/AppIcon.icns"
    cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$bundle_id</string>
    <key>CFBundleName</key><string>$name</string>
    <key>CFBundleDisplayName</key><string>$name</string>
    <key>CFBundleExecutable</key><string>$exe</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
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
    codesign --force --sign "$SIGN_ID" "$app" >/dev/null 2>&1
    echo "  ✓ $app"
}

make_app "MacToMac" "MacToMac" "$SENDER_BIN" \
    "local.mactomac.sender" "iMacを見つけて画面を送るために使います" TX
make_app "MacToMac Display" "MacToMacDisplay" "$DISPLAY_BIN" \
    "local.mactomac.display" "MacBookからの画面を受け取るために使います" RX

# iMac に送りやすいよう zip も作る
rm -f "$OUT/MacToMac Display.zip"
(cd "$OUT" && ditto -c -k --keepParent "MacToMac Display.app" "MacToMac Display.zip")
echo "  ✓ $OUT/MacToMac Display.zip(これを iMac に AirDrop)"
echo "完了"
