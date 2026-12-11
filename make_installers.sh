#!/bin/bash
# TX(MacBook 用・送信)と RX(iMac 用・受信)のインストーラー(.pkg)を作る
#   dist/MacToMac-TX-<版>.pkg  → /Applications/MacToMac.app
#   dist/MacToMac-RX-<版>.pkg  → /Applications/MacToMac Display.app
set -euo pipefail
export COPYFILE_DISABLE=1
cd "$(dirname "$0")"

VERSION=$(grep '^VERSION=' build.sh | cut -d= -f2)
./build.sh

DIST=dist
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$DIST"

make_pkg() {
    local kind="$1" app_name="$2" exe="$3" identifier="$4"
    local root="$WORK/$kind/root" scripts="$WORK/$kind/scripts" plist="$WORK/$kind/component.plist"
    mkdir -p "$root" "$scripts"
    ditto --norsrc --noextattr --noqtn "build/$app_name.app" "$root/$app_name.app"
    xattr -cr "$root/$app_name.app"

    # 古いのが動いていたら止める
    cat > "$scripts/preinstall" <<SH
#!/bin/sh
/usr/bin/pkill -x "$exe" 2>/dev/null || true
exit 0
SH
    # インストール後、ログイン中のユーザーで起動する
    cat > "$scripts/postinstall" <<SH
#!/bin/sh
U=\$(/usr/bin/stat -f%Su /dev/console)
if [ -n "\$U" ] && [ "\$U" != "root" ]; then
    /bin/launchctl asuser "\$(/usr/bin/id -u "\$U")" /usr/bin/sudo -u "\$U" /usr/bin/open "/Applications/$app_name.app" || true
fi
exit 0
SH
    chmod +x "$scripts/preinstall" "$scripts/postinstall"

    # 同じアプリが別の場所(build/ など)にあっても、必ず /Applications に入れる
    pkgbuild --analyze --root "$root" "$plist" >/dev/null
    /usr/libexec/PlistBuddy -c "Set :0:BundleIsRelocatable false" "$plist"

    local out="$DIST/MacToMac-$kind-$VERSION.pkg"
    pkgbuild --root "$root" --component-plist "$plist" --scripts "$scripts" \
        --identifier "$identifier" --version "$VERSION" \
        --install-location /Applications "$out" >/dev/null
    echo "  ✓ $out"
}

echo "▶ インストーラーを作成"
make_pkg TX "MacToMac" "MacToMac" "local.mactomac.tx"
make_pkg RX "MacToMac Display" "MacToMacDisplay" "local.mactomac.rx"
echo "完了"
