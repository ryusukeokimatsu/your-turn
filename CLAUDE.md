# your-turn 開発原則

このリポジトリ（`your-turn`）は、人間が GO（舵とトークン予算）を握ったまま 1 人で複数並列の AI を安全に回し、繰り返す判断・ノイズ・目視コストを **対象リポジトリ側の検査へ押し下げて減らす** ための Claude Code プラグインです。

## 譲れない境界原則

1. **外部 CLI / MCP 固有のパーサを `your-turn` に増やさない**
   - `scripts/yt/stop_gate.py` と `scripts/yt/path_guard.py` は、ボードに人が保存した返事を `yt.py approval grant --from-board` で記録にしたもの（項目・返事・選択肢・操作の順番・対象・文面・head SHA に結び付き、操作ごとに 1 回）かつ単一実行エンベロープ（先頭の単純 `cd <dir> &&` と非展開単一引用 `<<'EOF'` のみ許容）に一致するときだけ `allow` を返す。記録はあるが版・文面・実行状態が合わないときは `deny`、ボードに無い操作・複合抱き合わせは `ask` で止め、どちらも理由の 1 行にどのボード項目のどの選択肢で通るかを出す。会話の発言を承認の根拠にしない。
   - Bash の停止判定はクォート・リダイレクト・ヒアドキュメント境界を分離した各セグメントの先頭 `argv[0]` と最小限のサブコマンドで行い、`kubectl`・`terraform`・`KUBECONFIG`・環境別デプロイ制御・外部ツールの独自オプション値解析を `your-turn` 側で深追いしない。
   - 対象プロジェクト固有の安全境界は、**対象リポジトリ側の CI・GitHub Rulesets・Environments・lint・`CODEOWNERS`** へ置き、`retro` から強化 PR を提案して使うリポジトリ自体を育てる。
2. **下流の自然言語ヒューリスティクスではなく上流スキーマで解決する**
   - `recommendedChoice`・`stopReason`・`choiceBindings`・`askVersion` などの構造化欄を書き込み時に記録・検証し、後段で散文を推測しない。
3. **計測と較正の誠実さ**
   - 検証できないものを `0%` に見せない（未検証は `unknown` / `unverified`、非コードは `n/a`、判定ウィンドウ未満は分母外）。
   - 新規の散文ルールは最終手段とし、追加時は `yt.py retro watch add` で再発監視を紐づける。

## 実装・検査の制約

CI が強制する規則の一覧は `CONTRIBUTING.md` の「作法一覧」が正本。実装中に破りやすいものを次に挙げる。

- `scripts/yt/` は Python 3.9 標準ライブラリのみ。`cli.py` と `packs/` 以外は `yt.packs` を import しない。
- `scripts/yt/approval.py`・`scripts/yt/stop_gate.py`・`scripts/yt/drafts.py` の文字数と拒否理由の数を上限以下に保つ。上限を上げるのは `docs/threat-model.md` の「防ぐもの」の穴を塞ぐときだけ。
- シェルスクリプトは最初の `cd` より前に `unset CDPATH` を置き、macOS 標準の Bash 3.2 で動かす。
- 公開 OSS リポジトリのため、個人・組織固有のリポ名・チャンネル名・人名・秘密情報を混入させない。CI の `gitleaks` が検査するのはトークンと鍵だけで、固有名は検査しないため、書く人が確かめる。

詳細: `CONTRIBUTING.md` / `docs/threat-model.md`
