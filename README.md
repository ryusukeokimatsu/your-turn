<h1 align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/logo-en-dark.svg">
  <img src="images/logo-en-light.svg" alt="YOUR TURN!!!" width="760">
</picture></h1>

<p align="center"><strong>朝、ボードを開くと「自分が決めること」だけが根拠と選択肢つきで並んでいる。</strong><br>GitHub・Linear・Slack と作業セッションから「人が決めること」だけを 1 枚のボードに集め、任せ方を育てて配る Claude Code Plugin（<a href="README.en.md">English</a>）。</p>

<p align="center">
  <img src="images/demo-morning.gif" width="100%" alt="朝のひと回しデモ: 判断待ちが 1 枚に集まり、選択肢で答えると実行される"><br>
  <sub><a href="demos/morning-walkthrough.md">長尺ウォークスルー</a> · <a href="docs/architecture-and-formats.md#3-判断アイテム-1-件のライフサイクル">1 件の追跡と仕様内訳（参照用）</a> · <a href="images/hero.png">静止画</a></sub>
</p>

<a id="特徴"></a>
## 誰の何が変わるか

- **個人開発者・IC**: 外部ツールと複数セッションの確認待ちが 1 枚に集まり、選ぶだけで別セッションが実装や対応を進める。
- **チームリード**: `.your-turn/` で停止条件の下限と原則を共有し、育ったルールを計測値つきの PR で回収できる。
- **管理職**: 初期設定の補助があれば、日常はボードとチャットだけで回る。ターミナルは要らない（補助側の参照手順: [INSTALL.md](INSTALL.md#非エンジニアへの導入)）。

<a id="入れる"></a>
## 最短の始め方（3 手順）

**前提**: macOS / Linux の **Claude Code**（デスクトップアプリ推奨、`claude.ai` ログイン使用）および `jq`・`perl`・`shasum`・`python3`。外部連携（`gh`、Linear / Slack / Calendar MCP）はすべて任意。

1. **Plugin を入れる**:
   ```bash
   claude plugin marketplace add ryusukeokimatsu/your-turn
   claude plugin install your-turn@your-turn
   ```
2. **初期設定する**: 新しいセッションで **`/your-turn:setup`** を実行し、既定値のまま進めて自己点検に `[NG]` が無いことを確認する。
3. **集めて答える**: チャットで **「さあやるぞ」** と伝え、ブラウザのボードで選択肢を選んで **`Save reply`** を押し、チャットで **「答えた」** と伝える。

**日常利用で困ったらこれ 1 枚**: [docs/daily-guide.md](docs/daily-guide.md) ／ **参照資料（導入・日常利用では不要）**: [INSTALL.md](INSTALL.md) · [docs/architecture-and-formats.md](docs/architecture-and-formats.md) · [CONTRIBUTING.md](CONTRIBUTING.md) · [CHANGELOG.md](CHANGELOG.md)

## Before / After

| 場面 | 導入前 | 導入後（YOUR TURN!!!） |
|---|---|---|
| **判断待ちの把握** | ツールとセッションのタブを巡回して自分の番を探す | `TODO` を見るだけで、原典リンクつきの判断材料が揃う |
| **AI への委譲境界** | 毎回どこまで任せるか指示し直すか、確認が多すぎて手が止まる | マージ・外部送信・方針変更だけ止まり、通常作業は別セッションで進む（[境界仕様](docs/architecture-and-formats.md#1-仕組みの内訳と強制手段の対応表)） |
| **訂正の蓄積と剪定** | 同じ注意を繰り返すか、`CLAUDE.md` に文を足し続けて肥大化する | `/your-turn:flow-retro` で採用率・撤回率を数え、効かないルールは外す |
| **チームへの展開** | 個人のプロンプトが属人化し、安全の下限を揃えられない | リポジトリの初期値に個人の追加ルールを安全に重ねられる |

## 育つループ

<p align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/loop-ja-dark.svg">
  <img src="images/loop-ja-light.svg" width="100%" alt="集める → 判断する → 実行する → 測って仕組みが残る の循環図">
</picture></p>

実測値は [解説記事 (Zenn)](https://zenn.dev/ryskokmt/articles/db91969413acf9)、振り返りの動きは [retro デモ](demos/morning-walkthrough.md#2-振り返りflow-retroのひと回し) を参照してください。

## 導入前の確認事項

- **データの置き場**: ボードのデータは利用者本人の `claude.ai` Artifact 内、設定とルールは手元の Markdown / JSON に置かれる（[INSTALL.md](INSTALL.md#入れると作られるもの)）。
- **Claude 専用**: ボード画面・並列セッション起動・フックは Claude Code 専用（他のエージェントでのスキル単体利用: [INSTALL.md](INSTALL.md)）。
- **やめるとき**: いつでも無効化でき、書き出したルール束と集計ダイジェストは Markdown / JSON として手元に残る（[INSTALL.md](INSTALL.md#一時停止アンインストール)）。

<a id="使い方"></a>
## 日常の使い方

| 声かけ | 外部ツール巡回 | ボードの書き換え | いつ使うか |
|---|---|---|---|
| **「さあやるぞ」 / 「更新して」** | ○ する | 更新＋完了分の退避 | 朝一番や、最新状況の収集と片付けをまとめて行うとき |
| **「答えた」** | × しない | 承認分の実行＋更新 | ボードで `Save reply` した回答をまとめて進めるとき |
| **「今どうなってる？」** | ○ する | × しない | 書き換えずに今の確認待ち・待ち状況だけ知りたいとき |
| **「整理して」** | × しない | 完了分の退避のみ | 前日以前の DONE 項目と完了子セッションだけ片付けるとき |

ほかにも声かけだけで回せる操作があります（`/your-turn:help` 参照）。

<a id="スキル一覧"></a>
## 同梱スキル（11 本）

中心となる `flow-board`（判断集約）・`flow-retro`（計測と剪定）・`setup`（初期設定と自己点検）・`pair`（別モデル分担）に加え、Issue 実装・PR 対応・執筆・原則の補助スキル 7 本を同梱しています（全一覧は [INSTALL.md](INSTALL.md#入れると作られるもの)、コマンド確認は `/your-turn:help`）。

## 開発と貢献

不具合修正も、運用で育ったルール（チーム `.your-turn/` を経て公開デフォルトへ還元する提案）も PR を歓迎します。手順と添える計測値は [CONTRIBUTING.md](CONTRIBUTING.md) を参照してください。

## ライセンス

[MIT License](LICENSE)。同梱の原則の一部は [pstack](https://github.com/cursor/plugins)（MIT License）を参考にしています。詳細は [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) を参照してください。
