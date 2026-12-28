---
name: help
description: YOUR TURN!!! の使い方（毎日の声かけフレーズ、リンクの追加、ボード更新・整理、設定変更、一時停止）と現在の設定状況を、会話の言語（日本語・英語）に合わせて簡潔に表示する。`/your-turn:help` で呼ばれたとき、または「YOUR TURN の使い方教えて」「何ができる？」「How do I use YOUR TURN?」と聞かれたときに起動。
argument-hint: '[ja|en]'
license: MIT
---

# help（使い方と現在の設定を表示する）

YOUR TURN!!! の日常の頼み方・コマンド・現在の設定状況を 1 画面で案内する（詳細は `docs/`、全体の索引は `README.md`、ルール還元は `CONTRIBUTING.md`）。

## 言語の切り替え

1. 引数が `en` なら **英語**、`ja` なら **日本語** で出力する。
2. 引数が無いときは、直前のユーザー発言の言語に合わせる。

## 手順

1. 設定ファイル（`~/.your-turn/config/config.json`・`profile.md`）の有無を終了コード `0` で確認し（どちらか欠けていれば「未セットアップ」）、続けて `python3 -B <プラグインのルート>/scripts/yt.py setup check --prereq-only --project "$PWD" || true` で前提条件（`python3` / `gh` / `git`）の状態を取得する。
2. 決めた言語で、次の 3 節だけを短く出力する（余計な前置きは書かない）。

### 日本語で出す内容

- **普段のチャットでの頼み方**
  - **「さあやるぞ」 / 「更新して」**: タスク・PR・連絡ツール・進行中セッションを巡回してボードを最新化し、前日以前の DONE 退避と完了子セッションのアーカイブを行う
  - **「今どうなってる？」**（読み取り専用）: ボードやセッションを変えず、確認待ちと待ち状況だけを報告する
  - **「整理して」**: 再収集せず、前日以前の DONE 退避と完了済み子セッションのアーカイブ（復元可）だけを行う
  - **リンクや頼まれごとを貼る**: URL 等を貼って「確認して」「メモに残して」と伝えれば、裏取りしてボードやメモへ振り分ける
  - **スマホから回す**: `claude.ai` や Claude アプリからボードに回答でき、Mac の Remote Control（`claude rc` / `claude --rc`）セッションも操作できる
  - **「答えた」**（またはボードの REPLIED の「Send to Claude」ボタン）: ボードで保存した回答をまとめて進める（`Won't do` / `Already done` も選択肢として選んで保存し、Claude が元の置き場を確かめてから完了にする）
- **コマンド**
  - `/your-turn:setup` — 使うツール・止まる所・読む範囲を設定・変更する
  - `/your-turn:retro` — 記録を読み返して繰り返した注意を数え、防ぐ案を作り、前に入れた直しの要否を確かめる
  - `/your-turn:help`（`/your-turn:help en` で英語表示）— このヘルプを表示する
  - `/plugin disable your-turn` — 設定やボードデータを残したまま一時停止する（再開は `/plugin enable your-turn`）
- **いまの設定状況**
  - **保護レベル（YOUR TURN!!! フックと実行境界）**: 現在の環境でフック（`yt.py hook board-guard`・`yt.py hook stop-check`・`yt.py hook session-start`）が有効な導入形態か（Claude Code Plugin として有効か、`/plugin disable` で停止中か、スキル単体か）を最初に明示し、同じ項目の中で **個別コマンドの実行境界は Claude Code の `permissions` / `autoMode` や対象リポジトリ側に委ねていること**、**Codex・Antigravity 単体ではフック不在であること** も述べる（未セットアップ時も表示）。
  - **前提条件の状態**: 手順 1 の `yt.py setup check --prereq-only` の結果から必須ツール（`python3` / `gh` と認証状態 / `packs.github` 有効時の `git`）の状態を出し、`[NG]` / `[WARN]` があれば何が・なぜ必要かと直し方を示す（未セットアップ時も表示）。
  - `config.json` と `profile.md` があれば、ボード URL（`config.json` の `boardUrl` → 空なら `profile.md` の記載 → 無ければ「なし（会話に出力）」）・課題の置き場・連絡ツール・予定ツール・メモと振り返りの置き場・委任の強さ（既定「標準」）・聞かずに進めてよい操作（あれば）・会話の口調（既定「標準（変更なし）」）・有効パックを重複なく要約する（不明項目は推測せず `unknown` と明記し、文字数の都合で削らない）。無ければ `/your-turn:setup` または「さあやるぞ」での初期設定を案内する。

### 英語で出す内容 (When outputting in English)

- **Everyday Chat Prompts**
  - **"Let's start" / "Update board"**: Scan Issues, PRs, chat tools, and active sessions to refresh the board, and archive prior-day DONE items and completed worker sessions
  - **"What's the status?"** (read-only): Report pending items and blockers without modifying the board or sessions
  - **"Clean up board"**: Skip external scanning and only archive prior-day DONE items and completed worker sessions (restorable anytime)
  - **Paste any link or note in chat**: Share a URL or request ("check this", "save to notes") to investigate and route decisions or notes
  - **Drive from mobile**: Answer the board from `claude.ai` or the Claude app, or control Mac Remote Control (`claude rc` / `claude --rc`) sessions
  - **"Replied"** (or the "Send to Claude" button under REPLIED on the board): Execute saved board replies (`Won't do` / `Already done` are choices too; Claude checks the source before moving them to DONE)
- **Commands**
  - `/your-turn:setup` — Configure or update connectors, where to stop, and reading scopes
  - `/your-turn:retro` — Reread the records, count repeated corrections, propose fixes, and review whether earlier fixes are still needed
  - `/your-turn:help` (`/your-turn:help ja` for Japanese) — Show this guide
  - `/plugin disable your-turn` — Pause skills and hooks while keeping your board and config (`/plugin enable your-turn` to resume)
- **Current Configuration**
  - **Protection level (YOUR TURN!!! hooks & execution boundaries)**: State first whether this install runs the bundled hooks (`yt.py hook board-guard`, `yt.py hook stop-check`, `yt.py hook session-start`): enabled as a Claude Code plugin, paused by `/plugin disable`, or skills only. In the same item state that **command-level execution gates belong to Claude Code `permissions` / `autoMode` and target repository rules** and that **hooks are absent in standalone Codex or Antigravity** (include even when unconfigured).
  - **Prerequisites**: Summarize Step 1's `yt.py setup check --prereq-only` result for required tools (`python3`, `gh`, and `git` when `packs.github` is on), surfacing any `[NG]` / `[WARN]` with why it is needed and how to fix it (include even when unconfigured).
  - Summarize board URL (`config.json` `boardUrl`, falling back to `profile.md` URL, or "none (chat output)" if absent), issue tracker, chat tool, calendar, notes/retrospectives folders, delegation level (default `"standard"`), operations allowed without asking (if any), conversation tone (default `"standard (unchanged)"`), and enabled packs concisely without duplicate facts (write `unknown` if unreadable and never drop items for brevity), or prompt `/your-turn:setup` if unconfigured.

出典: 状態要約の提示基準は pstack v0.15.51（cursor/plugins、MIT ライセンス。著作権表示は `skills/board/references/pstack-LICENSE.txt`）の `skills/ketchup/SKILL.md` を参考にした。
