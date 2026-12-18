# Gemini（Google）

pair の相手として Gemini を呼ぶときの呼び方。どの用途で選ぶかは、[SKILL.md](../../SKILL.md) の「役割と相手の選び方」にある。

## モデル

- Antigravity CLI（`agy`）で呼び、選べるモデル ID は `agy models` で確かめる。
- 具体的なモデル ID はスキル本体に固定せず、`~/.config/your-turn/profile.md` で指定されたモデル、または `agy models` で確認した利用可能なモデルを使う。`agy` は他社モデルも呼べるため、代替時のモデル指定も同じ方針で行う。

## 役割の帯域とモデル

[SKILL.md](../../SKILL.md) の「役割と相手の選び方」の役割に当てるモデル ID は、`agy models` の一覧から選んで `profile.md` に記載し、`--model` で指定する（未記載時は、その時点で利用可能な該当帯域のモデルを `agy models` で選んで `--model` に渡す）。

| 役割 | モデル帯域（目安） | 代わりのモデル帯域（呼べないとき） |
|---|---|---|
| 設計相談役、レビュー役、実装役、検証レビュー役 | 設計・実装・通読向けの上位推論 Gemini モデル | `agy` 経由の上位他社モデル |
| 書き手役 | 標準または軽量の Gemini モデル（簡単な作業と文書） | `agy` 経由の標準他社モデル |

## 呼び方

`<pair>` はこの pair スキルのフォルダパスである。

| 主担当 | 用途 | コマンド |
|---|---|---|
| どちらでも | 実装・調査 | `cd <repo> && agy -p "$(cat <prompt>)" --model <選んだモデルID> --mode accept-edits --sandbox --settings <pair>/assets/agy-build.json --output-format json < /dev/null > <out>` |
| どちらでも | レビュー | `cd <repo> && agy -p "$(cat <prompt>)" --model <選んだモデルID> --sandbox --settings <pair>/assets/agy-review.json --output-format json < /dev/null > <out>` |

- `~/.config/your-turn/profile.md` にリポジトリや言語別の許可設定ファイルの指定があれば、実装・調査の `--settings` には既定の `agy-build.json` の代わりにそのファイルを渡す。

## 気をつけること

- `agy` は、呼び出しの中で許可を求められず、許可の無い操作が 1 つでもあると、そこで空の応答で終わる。許可は [agy-review.json](../../assets/agy-review.json)（読むだけ）と [agy-build.json](../../assets/agy-build.json)（作業フォルダへの書き込みと基本の確認コマンド。コミット・push・`rm` は禁止）で、呼び出しごとに渡す（実装・調査は「呼び方」のとおり `profile.md` に指定があれば差し替える）。`find`（`-exec`・`-delete`）と `rg`（`--pre`）は任意のコマンド実行や削除に使えるため既定の許可に入れていない。結果の `denied_actions` が空で、応答が空でないことを確かめる。断られた操作がそのリポジトリの検証コマンド（テストや型検査など）なら、手元の許可ファイルに足す案をユーザーに出す。
- `--mode plan` は、調べたところで応答を終えるので使わない。`git diff` 等にも `--output` で書き出せる余地があるため、レビューの依頼文ではファイルの変更・作成を禁じ、呼び出し後に `git status` で作業ツリーが変わっていないことを確かめる。
- サインインしていないと `authentication required` で失敗する。そのときは、ユーザーに `agy` を引数なしで起動してサインインしてもらう。
