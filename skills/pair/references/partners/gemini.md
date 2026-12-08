# Gemini（Google）

pair の相手として Gemini を呼ぶときの呼び方。どの用途で選ぶかは、[SKILL.md](../../SKILL.md) の「相手の一覧」にある。

## モデル

- Antigravity CLI（`agy`）で呼び、選べるモデルは `agy models` で確かめる。

## 役割ごとのモデル

[SKILL.md](../../SKILL.md) の「役割に当てる」の役割に当てるモデルは、この表で決める。`agy --model` にはモデル ID（`agy models` の一覧にあるもの）を指定する。`agy` は Claude のモデルも呼べるので、Gemini の代わりの Claude は、`claude -p` やサブエージェントでなく、この表のモデルを使ってよい。

| 役割 | モデル | 代わりのモデル（呼べないとき） |
|---|---|---|
| 設計相談役、通読レビュー役、文書レビュー役、独立設計役 | `gemini-4-carbon-high` | `agy` 経由の `claude-opus-5-5-high` |
| 書き手役 | `gemini-4-neon-high`（簡単な作業と文書） | `agy` 経由の `claude-opus-5-5-medium` |

## 呼び方

`<pair>` はこの pair スキルのフォルダパスである。

| 主担当 | 用途 | コマンド |
|---|---|---|
| どちらでも | 実装・調査 | `cd <repo> && agy -p "$(cat <prompt>)" --model <役割のモデル> --mode accept-edits --sandbox --settings <pair>/assets/agy-build.json --output-format json < /dev/null > <out>` |
| どちらでも | レビュー | `cd <repo> && agy -p "$(cat <prompt>)" --model <役割のモデル> --sandbox --settings <pair>/assets/agy-review.json --output-format json < /dev/null > <out>` |

- `~/.config/your-turn/profile.md` にリポジトリや言語別の許可設定ファイルの指定があれば、実装・調査の `--settings` には既定の `agy-build.json` の代わりにそのファイルを渡す。

## 気をつけること

- `agy` は、呼び出しの中で許可を求められず、許可の無い操作が 1 つでもあると、そこで空の応答で終わる。許可は [agy-review.json](../../assets/agy-review.json)（読むだけ）と [agy-build.json](../../assets/agy-build.json)（作業フォルダへの書き込みと基本の確認コマンド。コミット・push・`rm` は禁止）で、呼び出しごとに渡す（実装・調査は「呼び方」のとおり `profile.md` に指定があれば差し替える）。`find`（`-exec`・`-delete`）と `rg`（`--pre`）は任意のコマンド実行や削除に使えるため既定の許可に入れていない。結果の `denied_actions` が空で、応答が空でないことを確かめる。断られた操作がそのリポジトリの検証コマンド（テストや型検査など）なら、手元の許可ファイルに足す案をユーザーに出す。
- `--mode plan` は、調べたところで応答を終えるので使わない。`git diff` 等にも `--output` で書き出せる余地があるため、レビューの依頼文ではファイルの変更・作成を禁じ、呼び出し後に `git status` で作業ツリーが変わっていないことを確かめる。
- サインインしていないと `authentication required` で失敗する。そのときは、ユーザーに `agy` を引数なしで起動してサインインしてもらう。
