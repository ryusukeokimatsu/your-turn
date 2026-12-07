---
name: help
description: YOUR TURN!!! の使い方（毎日の声かけフレーズ、リンクの追加、ボード更新・整理、設定変更、一時停止）と現在の設定状況を、会話の言語（日本語・英語）に合わせて簡潔に表示する。`/your-turn:help` で呼ばれたとき、または「YOUR TURN の使い方教えて」「何ができる？」「How do I use YOUR TURN?」と聞かれたときに起動。
argument-hint: '[ja|en]'
license: MIT
---

# help（使い方と現在の設定を表示する）

困ったときに、YOUR TURN!!! で使える日常の頼み方・スラッシュコマンド・現在の設定状況を 1 画面で案内する（設定・トラブル対処・チーム配布・外し方は `docs/` の参照ガイド群、全体の索引は `README.md`、貢献・ルール還元は `CONTRIBUTING.md` が担う）。

## 言語の切り替え

1. 引数に `en` が渡されたときは、会話の言語にかかわらず **英語** で出力する。
2. 引数に `ja` が渡されたときは、会話の言語にかかわらず **日本語** で出力する。
3. 引数が無いときだけ、直前のユーザー発言の言語（英語なら英語、日本語なら日本語）に合わせる。

## 手順

1. 設定ファイル（`~/.config/your-turn/config.json`・`profile.md`）と、作業リポジトリ内のチーム初期値（`.your-turn/` フォルダ内の `stop-rules.md` と `principles/` 配下の `.md`）の有無を、**対象が無い正常系でも終了コード `0` になる方法** で確かめてから、`.your-turn/` 内に実体があるファイルだけを読む（単体の `ls .your-turn`・`[ -d .your-turn ]`・`test -d .your-turn` や未確認パスへの直接 `Read`、リポジトリルートや symlink 境界を見ない相対 `Glob` のように、不在正常系でコマンド失敗［failed 表示］になったり境界を外れたりする確認は使わない）。
   - リポジトリ内の `.your-turn/` 確認（不在時・サブディレクトリ・非 Git 環境でも終了コード `0`）: `unset CDPATH; root="$(git rev-parse --show-toplevel 2>/dev/null || true)"; found=""; if [ -n "$root" ] && [ -d "$root/.your-turn" ] && [ ! -L "$root/.your-turn" ]; then [ -f "$root/.your-turn/stop-rules.md" ] && [ ! -L "$root/.your-turn/stop-rules.md" ] && found="$root/.your-turn/stop-rules.md"; if [ -d "$root/.your-turn/principles" ] && [ ! -L "$root/.your-turn/principles" ]; then p="$(find "$root/.your-turn/principles" -maxdepth 5 -type f -name '*.md' | sort)"; [ -n "$p" ] && found="${found:+$found$'\n'}$p"; fi; fi; printf '%s\n' "${found:-none}"` を使う。
   - `config.json` と `profile.md` のどちらかでも欠けていれば「未セットアップ（または一部未作成）」として扱う（有無確認も `[ -f ~/.config/your-turn/config.json ] && echo ok || echo none` 等、不在時に失敗にならない方法で行う）。
   - **前提条件・使う連携の状態確認（不在や不足があっても終了コード `0` で取得）**: `bash <このスキルのフォルダ>/../setup/scripts/self-check.sh --prereq-only --project "$PWD" --active-mcp "<このセッションで利用可能な MCP 名のカンマ区切り。無ければ none>" || true` を実行し、必須ツール（`jq` / `perl` / `shasum` / `python3` / `gh` と認証状態）と設定済みの使う連携に不足（`[NG]` / `[WARN]`）がないかを取得する。
2. 上の「言語の切り替え」で決めた言語で、次の 3 節だけを短く出力する（余計な前置きは書かない）。

### 日本語で出す内容

- **普段のチャットでの頼み方**
  - **「さあやるぞ」 / 「更新して」**（再収集＋更新＋整理）: タスク・PR・連絡ツール・進行中セッションを巡回してボードを最新化し、前日以前の DONE 退避と完了子セッションのアーカイブも行う
  - **「今どうなってる？」**（読み取り専用）: ボードもセッションも一切書き換えず、今の確認待ち・待ち状況だけを報告する
  - **「整理して」**（整理のみ・再収集なし）: 外部ツールの再巡回は省き、前日以前の DONE 項目の退避と完了済み子セッションのアーカイブ（いつでも復元可）だけを行う
  - **リンクや頼まれごとをそのまま貼る**: スレッドや記事の URL を貼って「確認して」「メモに残して」と伝えれば、裏取りして判断が要るものはボードへ、記録は Issue やメモへ振り分ける
  - **スマホから回す**: ボードにはスマホの `claude.ai` や Claude アプリから回答できる。Mac で Remote Control（`claude rc` / `claude --rc`）を有効にして始めたセッションは、外出先からもスマホの Claude アプリで同じセッションとして操作できる
  - **「答えた」**: ボードで選んで `Save reply` した回答をまとめて進める（補足なしの `Won't do` / `Already done` はボタンを押すだけで完了）
- **コマンド**
  - `/your-turn:setup` — 使うツール・読む範囲・既存スキルとの組み合わせを設定・変更する
  - `/your-turn:flow-retro` — 繰り返した訂正の集計・改善案作成と、計測日が来た仕組みの効果測定を行う
  - `/your-turn:help`（`/your-turn:help en` で英語表示）— このヘルプを表示する
  - `/plugin disable your-turn` — 設定やボードデータを残したまま一時停止する（再開は `/plugin enable your-turn`）
- **いまの設定状況**
  - **保護レベル（停止ゲート・フック）**: 現在の実行環境（Claude Code Plugin として有効／`/plugin disable` で一時停止中／Codex・Antigravity・単体スキル環境）で停止ゲート（`stop-gate.sh`）とフック（`board-guard.sh`・`skill-nudge.sh`・`session-start.sh`）が実際に効いているかを最初に明示し、同じ項目の中で **Codex・Antigravity 単体ではフック不在であること** と **実行時 fail-open の検知は `self-check` の範囲外であること** も述べる（未セットアップ時でも保護レベルは表示する）。
  - **前提条件・連携の状態**: 手順 1 の `self-check.sh --prereq-only` の結果から、必須ツール（`jq` / `perl` / `shasum` / `python3` / `gh` とログイン状態）および使う連携ごとの前提が揃っているかを出し、不足（`[NG]` / `[WARN]`）がある場合は何が・なぜ必要かと直し方（コマンドまたは本人のログイン手順）をそのまま見える形で示す（未セットアップ時でも必須ツールの状態を表示する）。
  - `config.json` と `profile.md` があれば、ボード URL（`config.json` の `boardUrl`。空なら `profile.md` の記載または「なし（会話に出力）」）・課題の置き場・連絡ツール・予定ツール・メモと振り返りの置き場（設定がある場合）・リポジトリ内のチーム初期値（手順 1 の失敗にならない方法で `.your-turn/` を確かめ、ある場合のみ記載）・委任の強さ（記載が無ければ「標準」）・会話の口調（`profile.md` に記載が無ければ「標準（変更なし）」）を、この返信だけで現在の動作状態が判断できるよう事実の重複なく箇条書きで簡潔に要約する（読み取れない状態は推測せず `unknown` と明記し、文字数の都合で必要な項目を削らない）。無ければ「未設定です。`/your-turn:setup` または『さあやるぞ』で初期設定できます」と案内する。

### 英語で出す内容 (When outputting in English)

- **Everyday Chat Prompts**
  - **"Let's start" / "Update board"** (fetch + update + clean up): Scan Issues, PRs, chat tools, and active sessions to refresh the board, and archive prior-day DONE items and completed worker sessions
  - **"What's the status?"** (read-only): Report pending items and blockers without modifying the board or archiving sessions
  - **"Clean up board"** (clean up only, no re-fetch): Skip external scanning and only archive prior-day DONE items and completed worker sessions (restorable anytime)
  - **Paste any link or note in chat**: Share a thread, PR, or article URL ("check this", "save this to notes") — AI investigates it, routes decisions to the board, and proposes where to record notes or follow-ups
  - **Drive from mobile**: Open and answer the board from `claude.ai` or the Claude app on your phone. A session you start on your Mac with Remote Control (`claude rc` / `claude --rc`) can be operated as the same session from the Claude app on your phone while you are away
  - **"Replied"**: Execute all saved replies from the board (`Won't do` / `Already done` without a note complete immediately on click)
- **Commands**
  - `/your-turn:setup` — Configure or update connectors, reading scopes, and skill coexistence
  - `/your-turn:flow-retro` — Analyze repeated corrections, propose rule/hook improvements, and evaluate due measurement items
  - `/your-turn:help` (`/your-turn:help ja` for Japanese) — Show this guide
  - `/plugin disable your-turn` — Pause skills and hooks while keeping your board and config (`/plugin enable your-turn` to resume)
- **Current Configuration**
  - **Protection level (stop gate & hooks)**: Always state first whether the stop gate (`stop-gate.sh`) and guardrail hooks (`board-guard.sh`, `skill-nudge.sh`, `session-start.sh`) are actually active in the current runtime environment (active as a Claude Code Plugin, paused via `/plugin disable`, or absent in standalone skill / Codex / Antigravity sessions), and in the same item state that **hooks are absent in standalone Codex or Antigravity** and that **runtime fail-open detection is outside `self-check`'s scope** (include this protection level even when not yet configured).
  - **Prerequisites & connector status**: Summarize Step 1's `self-check.sh --prereq-only` result for required tools (`jq`, `perl`, `shasum`, `python3`, `gh` and its login state) and enabled connectors, surfacing any missing `[NG]` / `[WARN]` items with what is missing, why it is needed, and how to fix it via commands or user sign-in steps (include required tool status even when not yet configured).
  - Summarize board URL (from `config.json`'s `boardUrl`, falling back to `profile.md` or "none (chat output)" if empty), issue tracker, chat tool, calendar, notes/retrospectives folders (when configured), repository team defaults (`.your-turn/` checked via Step 1's non-failing method so absence never produces a failed command, included when present), delegation level (defaulting to "standard" if omitted), and conversation tone (defaulting to "standard (unchanged)" if omitted in `profile.md`) concisely without duplicate facts so the user can judge the active setup from this reply alone (write `unknown` for unreadable state rather than guessing, and do not drop items to fit a word count), or prompt to run `/your-turn:setup` if not yet configured.

出典: 状態要約の提示基準は pstack v0.15.51（cursor/plugins、MIT ライセンス。著作権表示は `skills/principles/references/pstack-LICENSE.txt`）の `skills/ketchup/SKILL.md` を参考にした。
