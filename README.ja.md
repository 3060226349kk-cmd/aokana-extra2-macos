# 蒼の彼方のフォーリズム EXTRA2 · Mac ネイティブ移植

[简体中文](README.md) | **日本語** | [English](README.en.md)

Steam 版『蒼の彼方のフォーリズム EXTRA2』（Unity 2021.3.15f1、Windows x86）を、Apple Silicon でネイティブ動作する macOS アプリにする移植です。arm64 命令と Metal 描画で動き、Wine・CrossOver・Rosetta は使いません。

このリポジトリには**ゲームファイルは一切含まれていません**。Unity のバイナリやコンパイル済みシェーダーも含みません。ゲームはご自身で正規に購入してください。ビルド時に、お手元のゲームフォルダをビルドスクリプト（またはお使いの AI エージェント）に渡します。ゲームフォルダは読み取るだけで、変更もアプリへのコピーもしません。

> 非公式の移植です。sprite、NekoNyan、HIKARI FIELD、Unity Technologies とは関係ありません。

## しくみ

- **プレイヤーの差し替え**：同じバージョン（2021.3.15f1）の Unity macOS arm64 Mono プレイヤーで Windows 版プレイヤーを置き換え、ゲームロジック `Assembly-CSharp.dll` はそのまま動かします。クラスライブラリは macOS 版に差し替えます（ゲーム同梱の Windows 版は kernel32 を呼ぶため）。
- **シェーダー**：ゲームには D3D11 版と Vulkan 版しか入っていません。Unity 組み込みシェーダーと TextMeshPro のシェーダーは Unity エディターが公式ソースから Metal 向けにコンパイルします。ゲーム独自の 14 本は、Vulkan プログラムから ShaderLab ソースに戻してからコンパイルします。
- **ネイティブライブラリ**：`aokanaproc.dll`（WebP・Opus のデコードなど）は libwebp と libopus で arm64 向けに書き直しました。ゲームが使う user32・comdlg32・kernel32・GDI+ の呼び出しは `libaokana.dylib` が担います。Steam API はスタブに置き換えたので Steam は不要です。
- **データのマウント**：ランチャーがゲームフォルダ内のファイルをシンボリックリンクで `~/Library/Application Support/AokanaEXTRA2/Mount` にマウントします。セーブとログも同じフォルダに置かれます。

## テスト環境

| 項目 | バージョン |
|---|---|
| 機種 | Apple M1 Pro（MacBook Pro 16 インチ） |
| OS | macOS 27.2.1（26B131） |
| Xcode | 27.2（27B52）、Apple clang 21.0.0、Swift 6.4.2 |
| その他 | uv 0.12.17、mono 6.14.1（`mcs` コンパイラのみ使用）、spirv-cross 1.4.363 |

**動作要件**：Apple Silicon Mac、Xcode 26 以降。ビルドとテストは上の環境でしか行っていません。それより古い macOS や Xcode でのビルド・動作は保証しません。生成されるアプリの最低 OS は macOS 13 としていますが、27.2 未満では試していません。

## テスト済みのゲーム

Steam 版（NekoNyan / HIKARI FIELD 販売）、簡体字中国語、Unity 2021.3.15f1。ほかの版はテストしていません。

| ファイル | SHA-256 |
|---|---|
| `AokanaEXTRA2_Data/data.unity3d` | `930db87ecb4386bc750d7f4399d517404ec346cd06b3accfef21465cf9d47902` |
| `AokanaEXTRA2_Data/Managed/Assembly-CSharp.dll` | `bc4519f8067d0af63d992d52eabfac9563b9cf69ca195edf37fd155bac8ed056` |

ハッシュが一致しなくても動かないとは限りません。その版は未テストというだけです。

## 必要なもの

- Xcode（コマンドラインツールを含む）
- Homebrew：`brew install uv mono spirv-cross`。mono はビルド時に `mcs` コンパイラを使うだけで、生成されたアプリは mono に依存しません。
- Unity 2021.3.15f1 エディター（Apple Silicon 版、changeset `e8e88683f834`）。ダウンロード約 3 GB、インストール後は約 6.8 GB。
- 無料の Unity Personal ライセンス：エディターのバッチモードを動かすには、Unity Hub に Unity ID で一度サインインしてライセンスを有効化する必要があります。Unity の利用規約に従ってください。
- ネットワーク：ビルド中に libogg / libopus / opusfile / libwebp のソース、SMOL-V のソース、Python パッケージ（UnityPy、dnfile）もダウンロードします。ソースアーカイブは SHA-256 で検証します。

## ビルド

```sh
export GAME="/path/to/Aokana EXTRA2"   # ゲームのルートフォルダ（AokanaEXTRA2_Data を含む）
tools/install_editor.sh                # 1. Unity 2021.3.15f1 を /Applications/Unity/Hub/Editor/2021.3.15f1 にストリーミングでインストール
                                       # 2. Unity Hub を入れ、Unity ID でサインインして Personal ライセンスを有効化
tools/stage_unity_runtime.sh           # 3. エディターから macOS プレイヤーのランタイムを vendor/ にコピーし、全ファイルの SHA-256 を検証
./build_shaders.sh                     # 4. Metal シェーダーをコンパイル → build/metal_player/<日時>/MetalShaders.app
./build_app.sh                         # 5. アプリを組み立て → build/out/<日時>/苍之彼方的四重奏 EXTRA2.app
```

- 手順 1 は Unity Hub から同じバージョンを入れても構いません。インストール先は同じです。
- 手順 5 はネイティブおよびマネージド部品（`native/build_deps.sh`・`native/build_native.sh`）を再ビルドし、`tools/patch_font.py` でフォントバンドルへ Metal シェーダーを適用した上で、一時ディレクトリ内で厳格な署名検証を行ってからアトミックに配置します（既存の同名アプリは `~/.Trash` へ退避）。
- できた `.app` を「アプリケーション」か `~/Applications` に移せば完了です。シェーダーのコンパイルが済んだら、エディターと Unity Hub はアンインストールして構いません。手順 5 が使うのは `vendor/` と `build/` の中身だけです。
- シェーダーをコンパイルし直すときは、`build/shaderproj` を消してから手順 4 を実行してください。

> **手順 4 について**：シェーダーのコンパイルは 2026 年 11 月に手作業で用意した Unity プロジェクトで成功しています。現在の `build_shaders.sh` はプロジェクトの準備を自動化したもので、エディターを使わない部分（ゲーム独自シェーダー 14 本の復元、TextMeshPro シェーダーの抽出）は手元で試しましたが、エディターを呼ぶ最後の段階はまだクリーンな環境で一から通していません。失敗したら `build/logs/metal-build.log` を確認してください。

## 起動と設定

- 初回起動時、既定の場所（`~/Projects/Gal/Aokana-EXTRA2/game`）にゲームが見つからなければ、ゲームフォルダを選ぶダイアログが出ます。選んだ場所は記憶され、マウント前に全アーカイブの読み取り権限を検証します。
- セーブ・設定・自動バックアップ・ログ：`~/Library/Application Support/AokanaEXTRA2/`（`SaveData/`、`Backups/`、`Logs/Player.log`）。セーブ書き込みは POSIX アトミック置換（一時ファイル → `fsync` → rename）で行い、破損・途中切断された `.dat` は `Backups/` に隔離します（自動バックアップは最大 20 世代保持）。
- メニュー（簡体字中国語）：
  - 「编辑」（編集）：標準のカット・コピー・ペースト・全選択。システムダイアログとゲーム内 `TMP_InputField` の双方で `⌘V` 貼り付けに対応。
  - 「显示」（表示）：フルスクリーン切り替え（`⌃⌘F`、ノッチ領域を除外・XDR 通知の重複抑止）、「限 60 帧（省电）」（120Hz ProMotion 画面で既定オン、60Hz 画面は 60fps を維持）。
  - セーブ管理：セーブフォルダを開く、手動 ZIP バックアップ、Windows 版 `SaveData` インポート（事前バックアップ付き、`system.dat` のみのホワイトリスト取り込みによる既存スロット保護、全 CG 用 `GFLG` 補正、プレイ中ホットリロード対応）。
- トラックパッドは会話・バックログでは段階送り、CG 鑑賞の長尺画像では連続スムーズスクロールに自動切替。音声中断時の残サンプル復帰および `SIGTERM` 時の安全フラッシュ終了にも対応しています。
- 内部解像度の上限は 2560×1440 で、オリジナルと同じです。

## 検証状況と未確認項目

静的監査（P/Invoke 845/845 閉包・Metal シェーダー 76/76 検証）およびオフスクリーン Metal A–D 一貫検証（タイトル・設定・進行・バックログ・音声復帰・CG/音楽鑑賞・Sprite Viewer・セーブ/ロード往復とサムネイル・Windows セーブホット取り込み・`SIGTERM` 正常終了）は通過済みです。以下は実機フォアグラウンドでの長時間プレイ確認待ちです：

- 実機 120Hz 画面での目視フレーム感、スリープ復帰・外付け機器ホットプラグ
- OP / ED ムービーのフォアグラウンド視聴
- 2K 解像度での「图像高清化」（a4kCNN）実プレイ画質
- カーソルの自動移動

問題があれば `Player.log` を添えて issue を立ててください。

## AI エージェント向けのメモ

プレイヤーの代わりにビルドするエージェントへ：

1. まずプレイヤーにゲームフォルダのパスを尋ねてください。ゲームファイルをリポジトリにコピーしたりコミットしたりしないでください。
2. 上の SHA-256 表で版を確かめ、一致しなければ「この版は未テスト」とプレイヤーに伝えてから進めてください。
3. 手順 2 の Unity Hub へのサインインは必ずプレイヤー本人が行います。アカウント情報やパスワードを代わりに入力しないでください。
4. 「ビルド」の順に実行してください。各スクリプトの冒頭コメントに用途と環境変数が書いてあります。エラーが出たら、まずスクリプトの出力と `build/logs/` を読んでください。

## ファイル構成

| パス | 内容 |
|---|---|
| `build_app.sh` | `.app` の組み立て：プレイヤーのコピー、Info.plist の作成、`data.unity3d` へのパッチ、署名 |
| `build_shaders.sh` | シェーダー用プロジェクトの準備と Unity による Metal シェーダーのコンパイル |
| `native/launcher.m` | アプリの入口：ゲームフォルダの特定、データのマウント、Unity プレイヤーの起動 |
| `native/aokana_native.m` | `libaokana.dylib`：aokanaproc（WebP / Opus / InitAspect）、Win32 と GDI+ の一部、dataPath のリダイレクト、60 fps 制限、フルスクリーン描画領域の補正 |
| `native/AokanaMac.cs` | マネージド側のブートストラップ：内部呼び出しの登録、TextMeshPro マテリアルの修正 |
| `native/gen_steam_stub.py` | ゲーム内の Steamworks.NET 宣言から steam_api スタブを生成 |
| `native/build_deps.sh`、`native/build_native.sh` | 静的依存ライブラリ、ネイティブ部品 |
| `tools/stage_unity_runtime.sh`、`tools/unity_runtime.sha256` | エディターからのランタイム抽出と検証 |
| `tools/install_editor.sh` | Unity Hub を使わずにエディターをストリーミングでインストール |
| `tools/patch_data.py`、`tools/patch_font.py`、`tools/transplant_shaders.py` | macOS 用 `data.unity3d`・フォントバンドルの生成：グラフィックス API を Metal に変え、Metal シェーダーを名前で差し替え |
| `tools/gen_custom_shaders.py`、`tools/build_smolv_decode.sh`、`tools/unitypackage_extract.py`、`tools/unity/MetalShaderBuild.cs` | シェーダーの復元とコンパイル |
| `tools/extract_exe_icon.py` | ゲームの exe からアイコンを抽出 |
| `tools/qa_run.zsh`、`tools/qa_refresh.zsh` など | テスト・解析用スクリプト（セーブを分離した試走、スクリーンショット、GPU/CPU 計測、Unity ファイルの調査） |

## 謝辞

- [leycec/aokana-linux](https://github.com/leycec/aokana-linux)：『蒼の彼方のフォーリズム』本編の Linux 移植。Unity プレイヤーを差し替える発想はここから得ました
- [UnityPy](https://github.com/K0lb3/UnityPy)、[SPIRV-Cross](https://github.com/KhronosGroup/SPIRV-Cross)、[SMOL-V](https://github.com/aras-p/smol-v)、[dnfile](https://github.com/malwarefrank/dnfile)
- libopus、libogg、opusfile（Xiph.Org）、libwebp（Google）
- Unity プレイヤー・エディター・TextMeshPro の著作権は Unity Technologies にあります。プレイヤーご自身が Unity 公式から入手するもので、このリポジトリでは配布しません

## ライセンス

このリポジトリのコードは [GPL-2.0-or-later](LICENSE)（GPL 第 2 版またはそれ以降の任意の版）で公開しています。ゲーム本体、Unity のランタイム、その他のサードパーティ製コンポーネントは対象外です。
