# Digitakt Sample Manager

Elektron Digitakt / Digitakt II向け、macOSのネイティブサンプル管理アプリです。

[English README](README.md)

![Digitakt IIの+DriveとProject RAMを表示した2ペイン画面](docs/screenshots/digitakt-ii-project-ram.webp)

**v1.0.1 公開候補版（build 18）** · macOS 14以降 · USB MIDI · 日本語／英語対応

> [!IMPORTANT]
> 本アプリはElektron公式製品ではありません。パターン、トラック、サンプルロックの参照番号は変更しません。作曲前のサンプル整理を想定しているため、実機を編集する前にプロジェクトをバックアップしてください。

## 機能

- +DriveとProject RAMを並べた2ペインで、サンプルの複数選択、ドラッグ＆ドロップ、RAMの移動・解除。
- +Drive内の登録済みサンプルを緑色とRAM番地で表示。登録状況による絞り込み、並び替え。
- ダブルクリックで冒頭1秒を試聴、右クリックで全編を試聴。Mac内のキャッシュを再利用。
- Digitakt IIではMONO/STEREO判定、元ファイルを残したモノラル変換、RAM空き容量の概算表示。
- Digitakt IIからDigitakt OGの+Driveへのコピー。ステレオはモノラル化し、同名ファイルは上書きしない。

## ビルドと起動

macOS 14以降、Swift 6に対応するXcodeまたはCommand Line Toolsが必要です。

```sh
bash build-app.sh
open "Digitakt Sample Manager.app"
```

ローカル用のアドホック署名を行います。配布用の公証はしていません。Xcodeのプロジェクトファイルも同梱しています。

日本語を優先するMacでは日本語、それ以外では英語を表示します。アプリ個別の言語設定変更後はアプリを再起動してください。

## 安全な使用

- 既存プロジェクトではRAMを移動・解除するとパターンの音が変わることがあります。テスト用プロジェクトから試してください。
- 通信エラー時は自動で書き込みを再試行せず、Refreshで実機の状態を確認してから再開してください。
- RAM配置のJSON記録は音声ファイルやパターンのバックアップではありません。
- OG +Driveの削除は実ファイルの永久削除です。RAMからの解除と区別してください。
- RAM容量の表示は実機から取得したサンプルサイズに基づく概算です。

詳細な操作方法、対応機種、開発者向けテスト手順、動作検証状況は[English README](README.md)を参照してください。通信仕様の記録は[PROTOCOL.md](PROTOCOL.md)です。

## ライセンス

Copyright © 2026 junelectric. GNU General Public License version 3 only（GPL-3.0-only）。[LICENSE](LICENSE)を参照してください。
