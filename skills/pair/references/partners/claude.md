# Claude（Anthropic）

pair の相手として Claude のモデルを呼ぶときの呼び方。どの用途で選ぶかは、[SKILL.md](../../SKILL.md) の「役割と相手の選び方」にある。

## モデル

- 主担当でもサブエージェントでも Opus を既定にする。
- 主担当が Claude Code のとき、「自分と同じ会社の別のモデル」は、主担当と別のモデルを `model` に指定したサブエージェントで呼ぶ。

## 呼び方

| 主担当 | 用途 | コマンド |
|---|---|---|
| Claude Code | どれでも | サブエージェントに `model` を指定して頼む |
| Codex / Gemini | 実装・調査 | `claude -p --model opus --permission-mode acceptEdits --add-dir <repo> --allowedTools '<検証に使うコマンド>' --no-session-persistence < <prompt> > <out>` |
| Codex / Gemini | レビュー | `claude -p --model opus --permission-mode plan --add-dir <repo> --no-session-persistence < <prompt> > <out>` |

## 気をつけること

- サンドボックス内からは Claude Code の認証情報を読めず `Not logged in` で失敗することがある。そのときはサンドボックス外での実行をユーザーに承認してもらってから呼ぶ。
- `--permission-mode plan` は `~/.claude/plans/` にプランファイルを書き出すことがあるため、依頼文で標準出力のみに返すよう伝えるか、終了後に確認する。
