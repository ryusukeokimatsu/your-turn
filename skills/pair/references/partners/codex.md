# Codex（OpenAI）

pair の相手として Codex を呼ぶときの呼び方。どの用途で選ぶかは、[SKILL.md](../../SKILL.md) の「役割と相手の選び方」にある。

## モデル

- `~/.codex/config.toml` の `model` を既定にする。
- 具体的なモデル ID はスキル本体に固定せず、利用者が `~/.codex/config.toml` または `~/.your-turn/config/profile.md` で指定したモデルを使う。

## 役割の帯域とモデル

[SKILL.md](../../SKILL.md) の「役割と相手の選び方」の役割に当てるモデルは、下の方針で使い分ける。`-m` は `profile.md` や利用者の指定で役割ごとのモデル ID が与えられているときだけ付ける。

| 役割 | モデル帯域（目安） | 指定が無いときのフォールバック |
|---|---|---|
| 実装役（通常の変更）、書き手役 | `~/.codex/config.toml` の既定（または軽量・高速なモデル） | `-m` 省略（既定モデル） |
| 実装役（難度の高い変更）、検証レビュー役、設計相談役、レビュー役 | 推論の強い上位モデル（`profile.md` 指定時） | `-m` 省略（既定モデル） |

## 呼び方

| 主担当 | 用途 | コマンド |
|---|---|---|
| Claude Code / Gemini | 実装・調査 | `codex exec [-m <指定モデル>] -s workspace-write -C <repo> -o <out> - < <prompt>` |
| Claude Code / Gemini | レビュー | `codex exec [-m <指定モデル>] -s read-only -C <repo> -o <out> - < <prompt>` |
| Codex（同じ会社の別モデル） | レビュー | `codex exec -m <主担当と別のモデル> -s read-only -C <repo> -o <out> - < <prompt>` |

## 気をつけること

- `workspace-write` はネットワークを使えないことがある。依存の取得が要る検証は主担当が実行する。
