# 他のMacで LectureCapture を使う方法

動作条件：**macOS 15 以降**（Apple Silicon・Intel のどちらでも可。配布版はユニバーサル）。外部サービスやネットワークは不要です。

## 方法A：配布パッケージを渡す（手軽・少人数向け）

```sh
scripts/package_app.sh
# → dist/LectureCapture-0.1.0.dmg と dist/LectureCapture-0.1.0.zip
```

dmg（または zip）を、AirDrop・USB メモリ・学内のファイル共有などで渡します。受け取った側の手順は、dmg に同梱した「はじめにお読みください.txt」（`docs/DISTRIBUTION_README.txt`）のとおりです。

1. `LectureCapture.app` を「アプリケーション」フォルダへドラッグします。
2. 初回に「開発元を検証できません」と表示されたら、**システム設定 › プライバシーとセキュリティ** の［このまま開く］を押します。
   - ターミナルが使える人は `xattr -dr com.apple.quarantine /Applications/LectureCapture.app` でも構いません。
   - macOS 15 以降は、右クリック →［開く］ではこの警告を回避できません。
3. 画面収録と、必要ならアクセシビリティを許可し、アプリを再起動します。

**この方法の注意点**
- Apple の公証を受けていない（ad-hoc 署名）ため、上の手順 2 が必要です。`spctl` での判定は `rejected` です。
- 版を更新して入れ替えると、受け取った側の Mac でも画面収録・アクセシビリティの許可がやり直しになります（署名が版ごとに変わるため）。

## 方法B：Developer ID で署名し、公証して配る（多人数・学外向け）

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
- `Resources/Info.plist` の `CFBundleIdentifier`（現在は `local.lecturecapture.app`）は、組織のドメインに合わせたもの（例：`jp.ac.<大学>.lecturecapture`）に変えておくことを推奨します。

## 方法C：各Macでソースからビルドする（開発者向け）

```sh
xcode-select --install          # Command Line Tools（Xcode でも可）
git clone <このリポジトリ> && cd screen_capture
scripts/build_app.sh && open build/LectureCapture.app
```

自分のMacでビルドしたアプリは、ダウンロード扱い（隔離属性）にならないため、手順 2 の警告は出ません。

## 版を更新するとき

`Resources/Info.plist` の `CFBundleShortVersionString`（表示用の版）と `CFBundleVersion`（ビルド番号）を上げてから `scripts/package_app.sh` を実行します。ファイル名に版が入ります。

## 配布前の確認

- `Samples/` 以外の実録画プロジェクト（*.lecturecapture）には、画面の内容が含まれます。パッケージには入りませんが、リポジトリごと渡す場合は含めないでください（`.gitignore` で除外済み）。
