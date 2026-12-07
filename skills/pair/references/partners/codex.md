# Codex（OpenAI）

pair の相手として Codex を呼ぶときの呼び方。どの用途で選ぶかは、[SKILL.md](../../SKILL.md) の「相手の一覧」にある。

## モデル

- モデルは `-m <モデル>` で指定する。役割ごとのモデルは `profile.md` の `pair` の個人拡張に従い、指定が無ければ `~/.codex/config.toml` の `model` を既定にする。
- 範囲がはっきりした機械的な作業には、軽量なモデルを使ってよい（速いが、込み入った不具合や複数の箇所にまたがる変更では上位のモデルを使う）。

## 呼び方

| 主担当 | 用途 | コマンド |
|---|---|---|
| Claude Code / Gemini | 実装・調査 | `codex exec [-m <モデル>] -s workspace-write -C <repo> -o <out> - < <prompt>` |
| Claude Code / Gemini | レビュー | `codex exec [-m <モデル>] -s read-only -C <repo> -o <out> - < <prompt>` |
| Codex（同じ会社の別モデル） | レビュー | `codex exec -m <主担当と別のモデル> -s read-only -C <repo> -o <out> - < <prompt>` |

## 気をつけること

- Git 管理外のフォルダでは `--skip-git-repo-check` が要る。
- `workspace-write` はネットワークを使えないことがある。依存の取得が要る検証は主担当が実行する。
