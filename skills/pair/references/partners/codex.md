# Codex（OpenAI）

pair の相手として Codex を呼ぶときの呼び方。どの用途で選ぶかは、[SKILL.md](../../SKILL.md) の「相手の一覧」にある。

## モデル

- `~/.codex/config.toml` の `model` を既定にする。
- 範囲がはっきりした機械的な作業を任せるときは、より軽量なモデルを指定してよい（速いが、込み入った不具合や複数の箇所にまたがる変更では既定モデルを使う）。

## 役割ごとのモデル

[SKILL.md](../../SKILL.md) の「役割に当てる」の役割に当てるモデルは、この表で決める。呼ぶときは `-m` で明示する。

| 役割 | モデル | 代わりのモデル（呼べないとき） |
|---|---|---|
| 標準実装役 | `gpt-6.2-sol` | `gpt-6.2-astra` |
| 強い実装役、検証レビュー役、独立設計役 | `gpt-6.2-astra` | `gpt-6.2-sol` |

## 呼び方

| 主担当 | 用途 | コマンド |
|---|---|---|
| Claude Code / Gemini | 実装・調査 | `codex exec -m <役割のモデル> -s workspace-write -C <repo> -o <out> - < <prompt>` |
| Claude Code / Gemini | レビュー | `codex exec -m <役割のモデル> -s read-only -C <repo> -o <out> - < <prompt>` |
| Codex（同じ会社の別モデル） | レビュー | `codex exec -m <主担当と別のモデル> -s read-only -C <repo> -o <out> - < <prompt>` |

## 気をつけること

- `workspace-write` はネットワークを使えないことがある。依存の取得が要る検証は主担当が実行する。
