# YOUR TURN!!! Reference Guide: Troubleshooting

[日本語](troubleshooting.md)

How to read and fix findings from `skills/setup/scripts/self-check.sh`. The check runs automatically at the end of `/your-turn:setup` and can also be run directly via `bash <path-to-your-turn>/skills/setup/scripts/self-check.sh`.

## Self-Check Outputs and Fixes

| Output | Meaning & Fix |
|---|---|
| `[OK]` | Config file syntax, `hooks.json` registration, standalone `session-start.sh` execution, board URL format, and team defaults detection passed. Live `read_db` reachability is also checked inside the Claude Code session |
| `[WARN] ボード URL が未設定` / `旧形式の URL` | Running in chat-output mode or reading a legacy URL from `profile.md`. Re-run `/your-turn:setup` in the Claude Code Desktop app to publish a board or consolidate into `config.json` |
| `[WARN] Plugin フックなし` | Running in standalone Agent Skills mode without Plugin hooks. Install as a Claude Code Plugin to enable guardrail hooks |
| `[NG] 必須コマンド ...` / `必須ツール ...` / `連携 ...` | Check the reported missing item and reason. Items tagged `[承認後実行可]` are install or folder-creation commands that `/your-turn:setup` offers to run after your approval or that you can run directly in a terminal, while items tagged `[本人操作・完了待ち]` are logins or OAuth grants you must complete yourself before re-running |
| `[NG] 設定ファイルがありません` / `プロフィールがありません` | Initial setup is incomplete. Run `/your-turn:setup` to create both `config.json` and `profile.md` |
| `[NG] config.json ... 不正` / `ボード URL ... 不正` | `config.json` accepts only string `boardUrl` and object `requiredSkills` for `writing`, `principles`, and `pair`. Move all other settings to `profile.md` |
| `[NG] hooks.json ...` / `フック動作` | Run `claude plugin update your-turn@your-turn` and remove any duplicate legacy hooks from `~/.claude/settings.json` |
