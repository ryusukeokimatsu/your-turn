# CI

- ワークフローは `.github/workflows/` の 2 本（`test.yml`、`lint.yml`）。
- どちらも Node 20 と npm を使う。依存は `npm ci` で入れる。
- キャッシュするのは npm のキャッシュの置き場（`~/.npm`）だけ。`node_modules` はキャッシュしない。
- 2026-11 の 1 か月の CI の時間の中央値は、`test.yml` が 4 分 10 秒、`lint.yml` が 1 分 50 秒。依存の取り込みは 40 秒前後。
