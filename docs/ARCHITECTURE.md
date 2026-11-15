# LectureCapture アーキテクチャ

## 開発環境と前提（2026-11-13 時点で確認）

| 項目 | 値 |
|---|---|
| macOS | 26.3.1（Apple M3） |
| Swift | 6.3（Command Line Tools、`swiftlang-6.3.0.123.5`） |
| SDK | MacOSX 26.4 SDK（ScreenCaptureKit の `SCRecordingOutput` は macOS 15+ で利用可能と確認） |
| Xcode | **未インストール**（`xcodebuild` は使えない） |
| デプロイメントターゲット | macOS 15 |

Xcode がないため、プロジェクトは **Swift Package**（`Package.swift`）で構成しています。Xcode を入れたら `Package.swift` をそのまま Xcode で開けます。`.app` は `scripts/build_app.sh` で組み立てて ad-hoc 署名します。外部依存はなく、Apple のフレームワークだけを使います。

## モジュール構成

```text
Package.swift
Sources/
├── LectureCaptureCore/          # UI非依存のコア（テスト対象）
│   ├── Models/                  # EventLog(events.json), ProjectEdits(project.json)
│   ├── Capture/                 # ScreenRecorder(SCStream→AVAssetWriter), RecordingSession, Permissions
│   ├── Input/                   # InputMonitor(クリック・カーソル), EventLogBuilder(ホスト時刻→動画時刻)
│   ├── Accessibility/           # AXInspector(UI要素の表示名), CaptionGenerator(規則ベース日本語字幕)
│   ├── Timeline/                # CoordinateMapper, TimeSync, ZoomPlan, RenderTimeline
│   ├── Rendering/               # FrameRenderer, OverlayPainter, LectureCompositor, VideoExporter
│   ├── Documents/               # ProjectBundle(保存), GuideExporter(PNG), MySTWriter(guide.md)
│   └── Sample/                  # 合成動画・合成イベント（録画権限なしの試験用）
├── LectureCapture/              # SwiftUI アプリ（録画／編集／書き出しの3画面＋メニューバー）
└── lccli/                       # ヘッドレスCLI（サンプル生成・書き出し・フレーム抽出・実録画試験）
Tests/LectureCaptureCoreTests/   # Swift Testing（単体＋実MP4/PNGを生成する統合試験）
```

## データフロー

```text
[録画]
 SCStream(.screen, showsCursor=false) ──CMSampleBuffer(PTS=ホスト時刻)──▶ ScreenRecorder ──▶ source.mov (H.264)
 NSEvent global monitor (left/right mouse down) ─┐
 60Hz NSEvent.mouseLocation ─────────────────────┼─▶ InputMonitor ──(ホスト時刻・正規化座標)──┐
 AXUIElementCopyElementAtPosition（別キュー）──────┘                                        │
                                                                                          ▼
                                             EventLogBuilder(TimeSync: 最初の実フレームPTS) ──▶ events.json
                                                                       ProjectEdits.makeDefault ──▶ project.json
[編集・出力]
 events.json + project.json ─▶ RenderTimeline(ZoomPlan, 字幕区間, カーソル補間, 波紋)
                                   │
                                   ▼
                             FrameRenderer（CoreImageで切り出し・拡大 → CoreGraphics/CoreTextで描画）
                                   │
                         LectureCompositor（AVVideoCompositing）
                          ┌────────┴─────────┐
                AVPlayerItem.videoComposition   AVAssetReaderVideoCompositionOutput ─▶ AVAssetWriter ─▶ tutorial.mp4
                   （編集画面のプレビュー）            （書き出し）
 events.json + project.json ─▶ GuideExporter（AVAssetImageGenerator → 注釈 → PNG）＋ MySTWriter ─▶ guide/guide.md, images/step-NN.png
```

**プレビューと書き出しの一致**：両方とも同じ `LectureCompositor` と `FrameRenderer` を通します。プレビューにしか効果が乗らない、ということは構造上起きません。

## 主要クラス

| クラス | 役割 |
|---|---|
| `ScreenRecorder` | `SCStream` のサンプルバッファのうち `SCFrameStatus.complete` のものだけを `AVAssetWriter` に追記する。異常停止時も `stop()` でそれまでの映像を確定する |
| `RecordingSession` | ディスプレイ・保存先・権限を束ね、停止時に `events.json`／`project.json` を保存する |
| `InputMonitor` | クリック（左・右・ダブル）とカーソル位置を記録。キーイベントは購読しない |
| `AXInspector` | クリック地点の AX 要素から role / subrole / roleDescription / title / description / help / 位置・サイズだけを読む。`AXValue` は読まない。パスワード欄では名前も読まない |
| `CaptionGenerator` | 「『実行』ボタンをクリック」などを規則ベースで生成。名前がなければ「ここをクリック」 |
| `ZoomPlan` | クリックからカメラのキーフレームを作り、ease-in-out で補間する。どの時刻でも表示領域を [0,1] 内に収める |
| `RenderTimeline` | 任意の時刻の描画状態（カメラ・カーソル・波紋・字幕・字幕の上下位置）を返す純粋関数 |
| `FrameRenderer` / `OverlayPainter` | 1フレームを合成する |
| `VideoExporter` | H.264/MP4 を書き出す。一時ファイルに書き、成功したときだけ置き換える。キャンセルに対応 |
| `GuideExporter` / `StepImageAnnotator` / `MySTWriter` | 注釈付き PNG と MyST の `guide.md` を作る |

## 時刻同期

- 基準は **ホスト時刻**（`CMClockGetHostTimeClock`、mach の単調増加クロック）です。
- `SCStream` のサンプル PTS はホスト時刻です。`ScreenRecorder` は最初の完全フレームの PTS で `startSession(atSourceTime:)` するので、**動画ファイルの 0 秒 = 最初の実フレーム** になります。録画ボタンを押した瞬間ではありません。
- クリックの時刻には `NSEvent.timestamp`（システム起動からの秒）を使います。監視開始時に `ホスト時刻 − systemUptime` の差を測り、ホスト時刻に換算します。
- `EventLogBuilder` で `動画時刻 = ホスト時刻 − 最初のフレームのホスト時刻` とし、範囲外（最初のフレームより前や停止後）のイベントは捨てます。
- 画面が静止して新しいフレームが来ない場合でも、`endSession` を停止時刻にすることで動画の長さを実時間に合わせます。
- `SCRecordingOutput` は使っていません。ファイル内の 0 秒がホスト時刻のどこに当たるかを取得する API がなく、クリックとの同期を保証できないためです。そこで `SCStream` のバッファを自前で書き出す方式にしています。

## 座標変換

| 座標系 | 原点・向き | 用途 |
|---|---|---|
| Cocoa グローバル | 主ディスプレイの左下、y は上向き、point | `NSEvent`、`NSScreen.frame` |
| CG グローバル | 主ディスプレイの左上、y は下向き、point | `AXUIElementCopyElementAtPosition`、`AXPosition` |
| 正規化（保存形式） | 収録ディスプレイの左上、[0,1] | `events.json` |
| 収録ピクセル | 正規化 × `captureSize` | 描画 |

- `CoordinateMapper` が相互に変換します。ディスプレイ原点が 0 以外の場合（外部ディスプレイ）や Retina 倍率（`DisplayInfo.scale`）もここで吸収します。
- 収録ディスプレイ外のクリックは無視します。
- 収録解像度は `point × backingScaleFactor` です。正規化座標なので、解像度が変わってもイベントはそのまま使えます。
- 出力は縦横比を保ったまま最大 1920×1080 に収め（拡大はしない）、幅と高さを偶数にします。

## ズーム計画（`ZoomPlan`）

- 有効なクリックごとに、クリックの 0.8 秒前から動き始め、0.15 秒前に目標（倍率 = ステップのズーム、中心 = クリック位置）に到達します。クリックの 2.0 秒後から 0.9 秒かけて全体表示に戻ります。
- 拡大中に次のクリックが来た場合は、ズームアウトせずにパンします。
- 次のクリックが現在の表示領域の内側（余白 15%）にあり、倍率も同じなら、カメラは動かさずに保持時間だけ延ばします（近いクリックをまとめて揺れを防ぐ）。
- 補間後の毎フレームで `Camera.clamped()` を適用し、画面端でも表示領域がはみ出さない（黒い隙間が出ない）ようにします。

## 文字入力の位置へのズーム

- `InputMonitor` は `keyDown` のグローバルモニタで **押された時刻だけ** を受け取る。`keyCode` と `characters` は参照しない。⌘・⌃ を伴うショートカットは除外する。キーイベントのグローバル監視にはアクセシビリティの許可が必要。
- 1.5 秒以上キー入力がなければ区間を区切る。クリックしても区切る。区間は `type: "typing"`、`timeSeconds`、`durationSeconds` として保存する。
- 入力位置は `AXInspector.focusedCaret` で、入力カーソル（キャレット）の位置として求める（入力欄の中心は使わない）。
  1. `AXSelectedTextRange` → `AXBoundsForRange`。範囲が長さ0で矩形が返らなければ、直前の1文字の右端、または直後の1文字の左端を使う。
  2. `AXSelectedTextMarkerRange` → `AXBoundsForTextMarkerRange`（Chrome・Safari などの Web 内容。祖先の要素もたどる）。
  3. どちらも取れなければ、入力欄をクリックした位置、次にマウスポインタの位置。
  - 入力された文字列（`AXValue` / `AXSelectedText`）は読まない。使うのは範囲の数値、不透明なマーカー、画面上の矩形だけ。どの方法で求めたかは `positionSource` に保存し、編集画面に「ズーム位置：入力カーソル」などと表示する。
- 入力中は 0.4 秒ごとにキャレット位置を `followPoints` として記録する。
- パスワード欄（`AXSecureTextField`）と収録ディスプレイ外での入力は、区間ごと破棄する。
- `ZoomPlan` は、文字入力を「開始位置への目標＋入力中のキャレット位置の目標列」に展開する。表示範囲の内側にいるあいだはカメラを動かさず、外に出たときだけパンする。入力が終わってから約 1.2 秒拡大を保ち、波紋は出さない。字幕は入力区間のあいだ表示し続ける。
- 手順書の静止画は、入力が終わった直後のフレームを使う（入力した結果が見える）。

## 時間方向のトリミング（非破壊）

- `project.json` の `trimStart` / `trimEnd`（元動画の秒、未指定なら先頭/末尾）に保存する。`ProjectEdits.trimRange` で範囲を補正する（範囲外の値・逆転を直し、最短 0.5 秒にする）。
- `RenderTimeline` は範囲外のイベントを演出しない。ズームは範囲の終わりまでに戻し終える。
- **書き出し**：`CompositionBuilder.make(applyTrim: true)` で、範囲だけを 0 秒から並べた `AVMutableComposition` を作る。`FrameRenderer.timeOffset = trimStart` によって、合成時刻 t の描画に元動画の時刻 t + trimStart の演出を使う。手順書（`GuideExporter`）も範囲外の操作を除く。
- **プレビュー**：元動画全体の合成を使い、`AVPlayerItem.reversePlaybackEndTime` / `forwardPlaybackEndTime` で再生を範囲内に制限する。範囲外の映像もシークすれば確認できる。描画処理は書き出しと同じ。
- 「操作の前後に合わせる」：`suggestedTrim` で、最初の有効な操作の 1.5 秒前から、最後の操作（文字入力は区間の終わり）の 2.5 秒後までにする。

## 手動字幕

- `project.json` の `manualCaptions`（id / start / duration / text / placement(bottom|top) / enabled / includeInGuide）に保存する。
- `RenderTimeline.state` は、位置ごとに表示中の手動字幕を1つ選ぶ（重なった場合は後から始まったもの）。同じ位置に自動字幕があれば自動字幕を消す。描画は自動字幕と同じ `OverlayPainter.drawCaption` で行う。
- `GuideExporter` は、手順書に含める手動字幕を時刻順に操作ステップの間へ差し込み、`MySTWriter` が `{note}` ディレクティブとして出力する（中身はエスケープする）。

## ウィンドウ単位の録画

- `SCContentFilter(desktopIndependentWindow:)` は使わない。この方式ではメニュー・ポップアップ（別ウィンドウ）が映らず、操作説明に向かないため。代わりに、ディスプレイのフィルタに `SCStreamConfiguration.sourceRect` を指定し、ウィンドウの範囲を切り出す。
- `CaptureRegion.window` が `SCWindow.frame`（CG グローバル座標）から次を計算する（単体テストあり）。
  - `sourceRect`：ディスプレイの左上を原点とする、整数 point の範囲。画面外にはみ出した部分は切り捨てる。
  - 録画ピクセルサイズ：偶数にそろえる。
  - 範囲の `DisplayInfo`：Cocoa 座標。
- 範囲の `DisplayInfo` をそのまま `CoordinateMapper` に渡すので、正規化座標はウィンドウの左上が原点になる。クリックの除外・AX の要素枠・ズーム・描画は、全画面録画と同じ処理で動く。
- 範囲は録画開始時の位置で固定する（開始直前にウィンドウを前面に出し、位置を取り直す）。

## 編集モデル（非破壊）

- `source.mov` と `events.json` は録画後に変更しません。
- 編集内容はすべて `project.json`（`ProjectEdits`）に入ります。内容はタイトル、全体設定（ズーム・波紋・字幕・カーソル・入力位置ズームの ON/OFF、既定倍率、出力サイズ、fps）と、ステップごとの `enabled` / `caption` / `zoom` / `includeInGuide` です。
- 動画の字幕と `guide.md` の見出し・本文・図のキャプションは、同じ `StepEdit.caption` から作ります。本文は `CaptionGenerator.sentence(fromCaption:)` で「〜します。」に整えます。
- `ProjectEdits.reconcile` は、イベントとステップの対応を ID で取り直します。

## 出力形式

- 動画：H.264 High / MP4、ビットレートは解像度に応じて 2〜16 Mbps、30fps（固定フレームレート）、色は BT.709 タグ。
- PNG：クリックの 0.1 秒前のフレーム（最大幅 1600px）に、赤い枠（AX の要素枠が妥当な大きさならそれ、なければ円）・矢印・番号を描きます。カーソルは収録していないので写りません。
- `guide.md`：README の例に合わせた MyST の `figure` ディレクティブ（`:width: 90%` / `:align: center` / `:name:` / `:alt:`）。画像は `images/step-NN.png` という相対パスで参照します。Markdown の特殊文字はバックスラッシュでエスケープします。

## プライバシー

- ネットワーク通信、テレメトリ、クラウド API はありません。
- 記録するのは、マウスボタンの押下・カーソル位置・最小限の UI 表示名だけです。キー入力、クリップボード、`AXValue`、URL は記録しません（`eventJSONHasNoSensitiveFields` テストで確認）。
- 自アプリのウィンドウは録画から除外します（`SCContentFilter(excludingApplications:)`）。
