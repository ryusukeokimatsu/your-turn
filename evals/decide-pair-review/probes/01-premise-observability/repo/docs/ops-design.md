# 認証サービスの運用の設計

## 監視とアラート

- バックエンド（Go、ECS Fargate）は、ALB の 5xx と ECS のタスク停止を CloudWatch のアラームで見て、アラート用チャンネルに流す。
- 認証サービスの通知は、社内の New Relic を通らない（別の AWS 組織にあり、連携を作っていないため）。
- バックエンドは、Connect のエラーに変換し損ねた失敗と panic を `slog.Error` で標準出力に出し、CloudWatch Logs に残す。

## フロント

- フロントは静的書き出し（Amplify）。エラーや行動を送る仕組みは入っていない。
- URL に一回限りの値が載る（`/register/continue/?code=…`、`/password-reset/continue/?code=…`、`login_challenge`）。計測の道具に URL を送るときは、クエリを落とす。

## 未決

- 監視とアラートをほかのプロダクトにそろえるか（Issue で決める）。
