# MacToMac

Intel iMac（2017年以降）を、Apple Silicon の MacBook Pro のモニターとして使うためのアプリ。
Thunderbolt ケーブルを1本挿すと、iMac が自動で MacBook の画面になる。

- **蓋を閉じている** → iMac がメイン画面
- **蓋を開けている** → iMac が拡張画面

## ダウンロード

| | 入れる Mac | インストーラー（最新版） |
|---|---|---|
| <img src="Resources/icons/TX.png" width="48"> **TX（送信）** | MacBook Pro | [⬇︎ MacToMac-TX.pkg](https://github.com/pisukarii/mactomac/releases/latest/download/MacToMac-TX.pkg) |
| <img src="Resources/icons/RX.png" width="48"> **RX（受信）** | iMac（Intel / Apple Silicon 両対応、macOS 13 以降） | [⬇︎ MacToMac-RX.pkg](https://github.com/pisukarii/mactomac/releases/latest/download/MacToMac-RX.pkg) |

過去の版は [Releases](https://github.com/pisukarii/mactomac/releases) から。

- TX → `/Applications/MacToMac.app`
- RX → `/Applications/MacToMac Display.app`

## 仕組み

```
[MacBook / TX]                                   [iMac / RX]
仮想ディスプレイを作る（CGVirtualDisplay）
  → ScreenCaptureKit で取り込み
  → HEVC で圧縮（メディアエンジン）
  → Thunderbolt Bridge 上の TCP ──────────────→  全画面で表示（AVSampleBufferDisplayLayer）
  ← キーボード・マウス操作を再現 ←──────────────  iMac のキーボード・マウス操作
```

- 通信経路は設定の「接続方法」で選ぶ（速い順に自動で選び、速い経路が繋がったら乗り換える）。
  1. **Thunderbolt** … Mac 同士を Thunderbolt 3/4・USB4 ケーブルで直結（Thunderbolt Bridge）。いちばん速い
  2. **LANケーブル** … MacBook 側は USB-C の LAN アダプタ / ハブ経由で、iMac の LAN ポートと直結、または同じルーターに接続
  3. **Wi-Fi** … 「自動（Wi-Fiも可）」の時だけ。遅延は大きめ
- インターネットには出ない（同じネットワーク内だけ）。
- 相手探しは Bonjour（`_mactomac._tcp`）。ケーブルを挿せば自動で繋がり、抜けば元に戻る。
- 蓋を閉じても止まらないよう、接続中だけ `pmset -a disablesleep 1` にする（切断で元に戻す）。

## インストール

1. 上のリンクから、MacBook に `MacToMac-TX.pkg`、iMac に `MacToMac-RX.pkg` を入れる。
   - 署名なしなので最初は止められる。右クリック →「開く」、またはシステム設定 →「プライバシーとセキュリティ」→「このまま開く」。
2. MacBook で、メニューバーの MacToMac アイコンから
   - 「画面収録」と「アクセシビリティ」を許可
   - 「蓋を閉じても動かす」の**初回セットアップ**（管理者パスワードを1回だけ入力）
3. 両方「ログイン時に起動」をオンにしておくと、以後はケーブルを挿すだけ。

## 使い方

- iMac で **⌃⌥⌘F** … MacBook の画面を一時的に隠す / 戻す
- 設定はどちらもメニューバーのアイコンから（小さい設定ウィンドウ）

## 既知の制限

- ⌘Tab・Spotlight・Mission Control のショートカットは iMac 側で先に取られる。
- 仮想ディスプレイは非公開 API なので、macOS のアップデートで動かなくなる可能性がある。
- ad-hoc 署名のため、作り直すたびに画面収録・アクセシビリティの許可をやり直す必要がある。

## ビルド

```bash
./build.sh            # build/ に .app を作る
./make_installers.sh  # dist/ に TX / RX の .pkg を作る
```

Xcode（Swift 5.9 以降）が必要。
