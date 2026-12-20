# JibunKit（日本語クイックスタート）

**自分専用の iOS アプリを、1 つのネイティブ SwiftUI 母艦にまとめて持ち歩こう。日々のビルドに Mac は不要です。**

[English README](README.md) · [AI / バイブコーディングガイド](docs/ai-vibe-coding.md) · [現在のリリース状況](docs/status.md) · [最新 IPA](https://github.com/y-aplus/JibunKit/releases/latest)

---

## こんな悩みを解決します

- **無料 Apple アカウント / SideStore の「3 アプリ枠」制限**：自作の SwiftUI ミニアプリを何個作っても、**1 アプリ枠** にまとめて入れられます。
- **Mac なしでビルド＆更新**：iPhone の **ビルド（Build）** アプリから GitHub Actions を回して IPA をビルドし、クラウドの iOS シミュレーターで画面確認して、SideStore でワンタップ更新できます。
- **AI コーディング（バイブコーディング）と最高の相性**：Claude Code / Codex / Cursor / Antigravity で作ったミニアプリを、`AGENTS.md` と自動チェックで他アプリを壊さずに安全に組み込めます。
- **既存アプリの取り込みにも対応**：他の GitHub リポジトリにある通常 iOS アプリも、Builder の GUI から自動判定・自動変換（Migrate）して下書き取り込みできます。

---

## 5 分で始める手順

### 1. 自分用のプライベートリポジトリを作成（1 コマンド）

Git・Python 3・ログイン済みの GitHub CLI（`gh`）がある環境で次を実行します：

```bash
python3 Tools/init-host.py --repo OWNER/my-jibunkit --build
```

プライベートリポジトリの作成、`upstream` / `origin` の設定、初回の IPA ビルド起動、Builder 用トークン作成 URL の表示まで自動で行います（手動手順は [docs/build.md](docs/build.md) を参照）。

### 2. iPhone にインストールして **ビルド** を設定

1. 生成された `JibunKit.ipa`（または [最新リリース IPA](https://github.com/y-aplus/JibunKit/releases/latest)）を SideStore / AltStore / Xcode でインストールします（[SideStore 手順](docs/sidestore.md)）。
2. JibunKit 内の **ビルド（Build）** を開き、画面のガイドに沿って `OWNER/REPO` を入力 → **GitHub でトークンを作成** → トークンを貼り付けて **保存** します。
3. **設定 → 接続とワークフローを診断** を押して、すべて緑チェックになることを確認します。

### 3. GUI からミニアプリを追加・作成・プレビュー

**ビルド → アプリと Feature** から、ターミナルを開かずに次の操作ができます：

- **アプリ・Feature を追加**：おすすめカタログから選ぶ、自分の GitHub リポ一覧から選ぶ、または URL を貼って自動判定（JibunKit Feature ならそのまま取り込み、通常の iOS アプリなら下書きへ自動移行）。
- **新しいミニアプリを作成**：名前とテンプレート（最小 / SwiftData 保存付き / API クライアント）を選ぶだけで `Modules/<Name>` を GitHub 上に生成。そのまま AI エージェントに開発を任せられます。
- **シミュレーター確認**：変更分または全ミニアプリをクラウドのシミュレーターで起動し、ライト/ダーク・日英のスクリーンショットをフルスクリーン拡大で確認。
- **AI 修正用にコピー**：移行やビルドでエラーが出たら、レポートカードの **AI 修正用にコピー** を 1 タップして Claude / Antigravity / ChatGPT に貼るだけで修正プロンプトになります。

---

## 毎日の使いやすさ

- **ランチャー画面**：リスト / グリッド表示の切り替え、お気に入りピン留め、ドラッグ並び替え、最近使った順 / 名前順ソートに対応。
- **1 タップ起動**：標準の **ミニアプリを開く** ショートカット（Siri・アクションボタン・ホーム画面アイコン化）と、ホーム画面 / ロック画面に置ける **ミニアプリ起動ウィジェット** に対応。
- **安全な管理とバックアップ**：ミニアプリごとの有効化・無効化・データ削除・利用同意管理、MetricKit クラッシュレポート表示、全選択・選択バックアップ＆復元に対応。

---

## さらに詳しく

- [AI / バイブコーディングガイド](docs/ai-vibe-coding.md) — AI にそのまま渡せるプロンプト集と GitHub Actions 無料枠の節約術
- [Builder 詳細ガイド](Modules/Builder/README.md) — スマホ完結のビルド・移行・upstream 同期の仕様
- [Feature 追加ガイド](docs/mini-apps.md) — パッケージ構成・互換性ルール・手動コマンド一覧
- [ビルド・署名・インストール](docs/build.md) — CI ワークフローとローカル Xcode ビルド
- [現在のリリース状況と検証境界](docs/status.md) — 実機確認済み・未確認の境界
