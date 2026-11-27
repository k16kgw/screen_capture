# 他のMacで LectureCapture を使う方法

動作条件：**macOS 15 以降**（Apple Silicon・Intel のどちらでも可。配布版はユニバーサル）。外部サービスやネットワークは不要です（インストール時のダウンロードを除く）。

| 方法 | 使う側に必要なもの | 向いている場面 |
|---|---|---|
| **A. インストールスクリプト（推奨）** | ターミナルで 1 行実行 | 通常はこれ。更新・削除も同じスクリプト |
| B. dmg / zip を渡す | Finder 操作＋初回の Gatekeeper 確認 | ターミナルを使わない人、オフライン |
| C. Developer ID で署名・公証 | ダブルクリックのみ | 多人数・学外へ配る（Apple Developer Program が必要） |
| D. ソースからビルド | Command Line Tools | 開発者 |

## 方法A：インストールスクリプト（推奨）

```sh
curl -fsSL https://raw.githubusercontent.com/k16kgw/screen_capture/main/install.sh | bash
```

[`install.sh`](../install.sh) は次を行います。

1. macOS 15 以降であることを確認する。
2. GitHub Releases の最新版 `LectureCapture.zip`（ユニバーサル）をダウンロードする。
   - Releases にまだ配布版がない場合は、自動でソースからビルドする（Command Line Tools が必要。なければ `xcode-select --install` を案内して止まる）。
3. 起動中なら終了させ、`/Applications/LectureCapture.app` を置き換える（`/Applications` に書き込めない場合は `~/Applications`）。
4. 署名が前の版と変わった場合（ad-hoc 署名の版を更新したとき）は、画面収録・アクセシビリティの古い許可を `tccutil reset` で消す。古い許可が残っていると、設定ではオンに見えても効かないため。
5. アプリを起動し、初回に必要な権限の設定を表示する。

`curl` でダウンロードしたファイルには隔離属性（`com.apple.quarantine`）が付かないため、公証を受けていない版でも「開発元を検証できません」の警告は出ません。

オプションは `bash -s --` の後に付けます。

```sh
# 版を指定する
curl -fsSL https://raw.githubusercontent.com/k16kgw/screen_capture/main/install.sh | bash -s -- --version 0.1.0
# 配布版を使わず、ソースからビルドして入れる
curl -fsSL https://raw.githubusercontent.com/k16kgw/screen_capture/main/install.sh | bash -s -- --source
# アプリを削除し、権限を取り消す（録画したプロジェクトは残る）
curl -fsSL https://raw.githubusercontent.com/k16kgw/screen_capture/main/install.sh | bash -s -- --uninstall
```

| オプション | 内容 |
|---|---|
| `--version X.Y.Z` | 指定した版を入れる（既定は最新版） |
| `--source` | ソースからビルドして入れる |
| `--zip FILE` | 手元の `LectureCapture-*.zip` から入れる（ネットワークのない Mac 向け） |
| `--dest DIR` | インストール先のフォルダ |
| `--no-open` | インストール後に起動しない |
| `--uninstall` | アプリを削除し、画面収録・アクセシビリティの許可を取り消す |

リポジトリを clone 済みなら `./install.sh --source` で、そのソースをビルドして入れられます。

### 配布版（GitHub Releases）を公開する手順

1. 手元の Mac で `scripts/test.sh` がすべて成功することを確認する（GitHub の macOS runner は仮想マシンで、動画のフレーム時刻の試験 `outputFrameTimesMatchSourceTimes` だけ結果が実機と異なるため、ワークフローではこの 1 件を除外している）。
2. `Resources/Info.plist` の `CFBundleShortVersionString` を新しい版（例：`0.2.0`）に上げて commit する（アプリ内の表示はタグの版で上書きされるが、ソースと揃えておく）。
3. タグを付けて push する。

   ```sh
   git tag v0.2.0
   git push origin main v0.2.0
   ```

4. GitHub Actions の `Release` ワークフロー（[`.github/workflows/release.yml`](../.github/workflows/release.yml)）が、テスト → ユニバーサル版のビルド → Releases への公開を行う。公開されるファイル：
   - `LectureCapture-<版>.dmg`：Finder で入れる人向け（方法B）
   - `LectureCapture-<版>.zip`：`install.sh --version` が取得する
   - `LectureCapture.zip`：`install.sh` が「最新版」として取得する（**この名前を変えないこと**）

Actions タブから `Release` を手動実行（Run workflow）すると、公開せずにビルドだけ行い、成果物を実行結果の Artifacts からダウンロードできます。

## 方法B：dmg / zip を渡す（ターミナルを使わない人向け）

Releases から dmg をダウンロードしてもらうか、手元で作って渡します。

```sh
scripts/package_app.sh
# → dist/LectureCapture-0.1.0.dmg、dist/LectureCapture-0.1.0.zip、dist/LectureCapture.zip
```

受け取った側の手順は、dmg に同梱した「はじめにお読みください.txt」（`docs/DISTRIBUTION_README.txt`）のとおりです。

1. `LectureCapture.app` を「アプリケーション」フォルダへドラッグします。
2. 初回に「開発元を検証できません」と表示されたら、**システム設定 › プライバシーとセキュリティ** の［このまま開く］を押します。
   - ターミナルが使える人は `xattr -dr com.apple.quarantine /Applications/LectureCapture.app` でも構いません。
   - macOS 15 以降は、右クリック →［開く］ではこの警告を回避できません。
3. 画面収録と、必要ならアクセシビリティを許可し、アプリを再起動します。

**この方法の注意点**
- Apple の公証を受けていない（ad-hoc 署名）ため、ブラウザや AirDrop で受け取ると上の手順 2 が必要です。`spctl` での判定は `rejected` です。
- 版を更新して入れ替えると、画面収録・アクセシビリティの許可がやり直しになります（署名が版ごとに変わるため）。設定でオンに見えても効かない場合は、アプリの［許可情報をリセット］を押してから許可し直します。方法A の `install.sh` はこのリセットを自動で行います。

## 方法C：Developer ID で署名し、公証して配る（多人数・学外向け）

Apple Developer Program（年額制。大学の組織アカウントがあればそれを利用）の **Developer ID Application** 証明書を使います。

```sh
# 一度だけ：公証用の認証情報をキーチェーンに保存（App 用パスワードは appleid.apple.com で発行）
xcrun notarytool store-credentials lecturecapture-notary \
  --apple-id <Apple ID> --team-id <TEAMID> --password <App用パスワード>

# 署名・公証・ステープルまで実行
SIGN_IDENTITY="Developer ID Application: <氏名> (<TEAMID>)" \
NOTARY_PROFILE=lecturecapture-notary \
scripts/package_app.sh
```

- 受け取った側はダブルクリックだけで起動でき、警告は出ません。
- 署名が版をまたいで同じなので、更新しても macOS の許可は維持されます。
- `Resources/Info.plist` の `CFBundleIdentifier`（現在は `local.lecturecapture.app`）は、組織のドメインに合わせたもの（例：`jp.ac.<大学>.lecturecapture`）に変えておくことを推奨します。変える場合は `install.sh` の `BUNDLE_ID` も合わせます。
- GitHub Actions で公証まで行うには、証明書（.p12）と公証用の認証情報を リポジトリの Secrets に登録し、ワークフローでキーチェーンに読み込む手順を追加する必要があります（現在のワークフローは ad-hoc 署名のみ）。

## 方法D：各Macでソースからビルドする（開発者向け）

```sh
xcode-select --install          # Command Line Tools（Xcode でも可）
git clone https://github.com/k16kgw/screen_capture.git && cd screen_capture
./install.sh --source           # build/LectureCapture.app を作って /Applications に入れる
```

`scripts/build_app.sh && open build/LectureCapture.app` で、インストールせずに起動することもできます。自分のMacでビルドしたアプリは隔離属性が付かないため、Gatekeeper の警告は出ません。

## 版を更新するとき

- GitHub Releases で配る場合：上の「配布版を公開する手順」のとおり、タグを push するだけです（版はタグ名、ビルド番号は Actions の実行番号になります）。
- 手元で作る場合：`Resources/Info.plist` の `CFBundleShortVersionString`（表示用の版）と `CFBundleVersion`（ビルド番号）を上げてから `scripts/package_app.sh` を実行します。`APP_VERSION=0.2.0 BUILD_NUMBER=5 scripts/package_app.sh` のように環境変数で上書きすることもできます。

## 配布前の確認

- `Samples/` 以外の実録画プロジェクト（*.lecturecapture）には、画面の内容が含まれます。パッケージには入りませんが、リポジトリごと渡す場合は含めないでください（`.gitignore` で除外済み）。
- リポジトリが **公開（public）** であることが、`install.sh` と Releases からのダウンロードの前提です。非公開にした場合、使う側は方法B か D を使います。
