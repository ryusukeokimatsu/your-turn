# YOUR TURN!!! Reference Guide (Configuration, Troubleshooting, Team Rollout & Uninstall)

> **Reference document (not required to start)**: Reference material for YOUR TURN!!! (the plugin that gathers pending human decisions onto one board) — **not needed for normal installation or daily use** (for the 3-step Quick Start see **[README.en.md#install](README.en.md#install)**; if you get stuck in daily use see **[docs/daily-guide.en.md](docs/daily-guide.en.md)**; for in-session prompts run `/your-turn:help`. 日本語: [INSTALL.md](INSTALL.md)).

<a id="install-claude-code-plugin--recommended"></a>
## Loading from a Local Development Clone

For normal installation, see **[README.en.md#install](README.en.md#install)**. Only when loading directly from a local repository clone (e.g., `~/sandbox/your-turn`) so `git pull` updates apply in place without cache copies, run `claude plugin marketplace add <local-path>`.

## Prerequisites Checklist & What Gets Created

### Prerequisites

- **Claude Code** (Desktop app recommended for spawning worker sessions and Artifact tools; falls back to chat Markdown output without Artifact support)
- **Required CLI tools**: `jq`, `perl`, `shasum`, `python3`
- **External connectors (all optional)**:
  - **GitHub CLI (`gh`)**: Authenticated via `gh auth login` when fetching PRs or GitHub Issues
  - **MCPs**: Linear, Slack, Chatwork, Google Calendar, etc. (auto-detected or configured in `profile.md`)
  - **External model CLIs (only when enabling `pair`)**: Codex CLI, Antigravity CLI (`agy`). Disabled by default (no automatic external code transmission); can also be blocked via `permissions.deny` in `~/.claude/settings.json`

<a id="what-gets-created"></a>
### What Gets Created

| Location | Details |
|---|---|
| Claude Code Plugin | 11 skills (`your-turn:<skill>`) and 4 guardrail hooks (`session-start.sh`, `stop-gate.sh`, `board-guard.sh`, `skill-nudge.sh`) |
| `~/.config/your-turn/` | `/your-turn:setup` writes `config.json` (hook settings: `boardUrl` and optional `requiredSkills` only) and `profile.md` (connectors, reading scopes, personal rules) |
| `claude.ai` | Creates a private board Artifact. **All items, reply histories, and archives live in your own `claude.ai` Artifact DB — reinstalling or switching machines restores everything from the same `boardUrl`** (effective rules and calibration digests can be exported locally anytime; see "When You Stop" below) |

<details>
<summary>All 11 included skills (click to expand)</summary>

| Skill | Purpose |
|---|---|
| `setup` | Default-driven onboarding, in-place config updates, and `self-check.sh` verification |
| `help` | Everyday chat prompts, commands, and current config summary in English or Japanese |
| `flow-board` | Collect pending decisions onto the board, process replies, and spawn worker sessions |
| `flow-build` | Drive a well-defined Issue from implementation to draft PR and bot review fixes |
| `flow-decide` | Investigate a decision Issue, present options with a recommendation, and record the outcome |
| `flow-pr-fix` | Wait for CI and bot reviews on your PR, fix issues, and reply to threads |
| `flow-pr-review` | Review someone else's PR and draft focused comments |
| `flow-retro` | Tally repeated corrections, evaluate adoption/reversals, and prune ineffective mechanisms |
| `pair` | Split design, implementation, and review across models (Codex, Gemini, separate Claude models) |
| `principles` | Load relevant engineering principles (bundled + `.your-turn/principles/`) before design or coding |
| `writing` | Keep docs, PR descriptions, and comments concise and decision-focused |

</details>

### Mechanical Gates vs. Prose Boundary

Hooks and `.your-turn/` rules are guardrails against accidental execution rather than a security sandbox (unexpected hook errors fail open — `self-check.sh` verifies prerequisites, config syntax, `hooks.json` wiring, and standalone `session-start.sh` output, not runtime fail-open; `--chat-approved` is self-attested; use `.your-turn/` in trusted repositories). For the canonical specification and full pointer table, see **[docs/architecture-and-formats.md#1-仕組みの内訳と強制手段の対応表](docs/architecture-and-formats.md#1-仕組みの内訳と強制手段の対応表)** (Japanese).

- **Mechanical (deterministic `deny` on enumerated patterns, non-bypassable on retry)**:
  - **`hooks/stop-gate.sh` + `stop-gate-check.py` + `approval.py`**: Intercepts enumerated `Bash` and MCP patterns (`git merge` / `gh pr merge` / `gh api pulls/*/merge` [with PR merge tokens bound to the approved head SHA, enforcing `--match-head-commit` / `sha` and live PR head match at consumption], force pushes [`-f`, `-uf`, `--force`, `--force-with-lease`, `+refspec`], major deploy CLIs, PR reviews/comments, Issue closes, Slack/Chatwork/Gmail sends, attendee Calendar invites — unwrapping common shell wrappers and command substitutions while excluding `_draft` tools), denying every attempt unless a valid one-time local approval token (`~/.local/state/your-turn/approvals/`) can be atomically consumed.
  - **`skills/flow-board/scripts/board-guard.sh`**: Denies AI writes to user reply fields (`reply`, `repliedAt`, `replies`), future timestamps, ungrounded `Recommended:` lines, and external-post approval items missing the full message draft — on retries as well (only formatting checks such as missing `handledAt` or `waitFor` target shape allow retry pass-through).
- **Prose (enforced by prompt instructions)**:
  - Custom internal CLIs outside the enumerated patterns, good-faith use of `--chat-approved`, and semantic judgments (whether an edit changes product policy, exceeds agreed scope, or relaxes a team stop condition) remain governed by [stop-rules.md](skills/flow-board/references/stop-rules.md), `.your-turn/stop-rules.md`, and `profile.md`.

## Reading Self-Check Results & Troubleshooting

At the end of `/your-turn:setup`, `skills/setup/scripts/self-check.sh` runs automatically and prints `[OK]`, `[WARN]`, or `[NG]` for each check (you can also run it manually).

| Output | Meaning & Fix |
|---|---|
| `[OK]` | Config file syntax, `hooks.json` registration & standalone `session-start.sh` execution, board URL format, and team defaults detection passed (live `read_db` reachability is also checked inside the Claude Code session) |
| `[WARN] ボード URL が未設定（空文字）` / `旧形式の URL` | Running in chat-output mode or reading a legacy URL from `profile.md`. Re-run `/your-turn:setup` in the Claude Code Desktop app to publish a board or consolidate into `config.json` |
| `[WARN] Plugin フックなし` | Running in standalone Agent Skills mode without the Plugin. Install as a Claude Code Plugin if you want guardrail hooks |
| `[NG] 前提コマンドが不足しています` | Install the missing CLI tool (`jq`, etc.) and re-run |
| `[NG] 設定ファイルがありません` / `プロフィールがありません` | Setup is incomplete. Run `/your-turn:setup` so both `config.json` and `profile.md` are created |
| `[NG] config.json ... 不正` / `ボード URL ... 不正` | `config.json` accepts only string `boardUrl` (`https://<host>/<path>` or `""`) and `requiredSkills` (string arrays under `writing`, `principles`, `pair`). Put all other personal settings in `profile.md` |
| `[NG] hooks.json ...` / `フック動作` | Update/reinstall the plugin (`claude plugin update your-turn@your-turn`) and ensure no duplicate v1 hooks remain in `~/.claude/settings.json` |

<a id="customizing-extending-and-replacing"></a>

## Customizing Personal Settings (Extending & Replacing)

Never edit files inside the installed Plugin directory directly (they are overwritten on update). Layer personal preferences in **`~/.config/your-turn/config.json`** and **`~/.config/your-turn/profile.md`**, either via `/your-turn:setup` (in-place diff edit) or directly in dotfiles:

| What to customize | Where | Default | How to extend or replace |
|---|---|---|---|
| **Connectors & reading scopes** | `profile.md` | Auto-selected from connected tools | List your issue tracker, chat tool (with scope adjustments), calendar, notes folder, and retrospectives folder (`none` if unused) |
| **Conversation tone** | `- Conversation tone:` in `profile.md` | Standard prose (no tone injected) | **Gal tone**: `gal tone` (optionally append adjustments such as `gal tone (keep emojis minimal)`; code, PRs, Issues, and docs remain in standard formal prose)<br>**Custom**: Describe any custom persona<br>**Standard / Disable**: Leave unset, `standard`, or `none` (`off`) |
| **Stop rules & delegation level** | `- 委任の強さ:` and `- 優先する規則:` in `profile.md` | Bundled [stop-rules.md](skills/flow-board/references/stop-rules.md) (4 floors) + repo `.your-turn/stop-rules.md` if present; delegation level `標準` (`standard`) | **Single knob (`委任の強さ`)**: `標準` (default) / `慎重` (also pause before unmarking draft PRs & Issue status changes) / `最小委任` (also pause before pushes, draft PR creation, bot thread replies & Issue body edits)<br>**Custom rules (`優先する規則`)**: Point to a section in `~/.claude/CLAUDE.md` or `AGENTS.md` as an additive stop rule |
| **Skill standards (`writing`, `principles`, `pair`)** | `requiredSkills` in `config.json` + `profile.md` | Prompts AI to read bundled `writing`, `principles` (+ repo `.your-turn/principles/`), and `pair` | **Extend**: `"requiredSkills": {"writing": ["your-turn:writing", "my-plugin:style"]}` + extra Markdown paths in `profile.md`<br>**Replace**: `"requiredSkills": {"principles": ["my-principles"]}` (`[]` disables nudges, including `.your-turn/principles/` nudges; keep `pair` non-empty when blocking external CLIs) |
| **External model CLIs (`pair`)** | `- 外部モデル（pair）:` in `profile.md` | `使わない` (disabled; no automatic external CLI calls) | Set to `使う` (enabled) to invoke Codex / Gemini `agy` (optionally with a custom `--settings` JSON path) |
| **Reversal window (`flow-retro`)** | `- Reversal window:` in `profile.md` | Checks adopted recommendations for reversals within **7 days** of the reply (structural/policy changes use individual check dates) | Set a custom day count such as `14 days` |

<details>
<summary>Minimal configuration example (click to expand)</summary>

`~/.config/your-turn/config.json`:

```json
{
  "boardUrl": "https://claude.ai/code/artifact/xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx",
  "requiredSkills": {
    "writing": ["your-turn:writing", "my-style-plugin:writing"]
  }
}
```

`~/.config/your-turn/profile.md`:

```markdown
# YOUR TURN!!! Profile
<!-- your-turn-defaults: 2 -->

## 使うツールと読む範囲
- ボード: `config.json` の `boardUrl`
- 課題の置き場: Linear, GitHub Issues
- 連絡ツール: Slack (direct mentions, DMs, threads started/replied by me, threads linked to my Issues/PRs)
- 予定ツール: Google Calendar (today's events)
- メモの置き場: `~/notes`
- 振り返りの置き場: `~/notes/retro`

## スキルの拡張・優先する規則
- 委任の強さ: 標準
- Conversation tone: standard
- 優先する規則: Layer "Approval Rules" in `~/.claude/CLAUDE.md` on top of `stop-rules.md`
- スキルの拡張・差し替え: Also read `~/dotfiles/writing-guidelines/` when using `writing`
- 外部モデル（pair）: 使う (pass `~/dotfiles/agy-build-go.json` to `agy --settings` in Go repos)
```

</details>

## Team Rollout (Guide for Tech Leads)

Teams share **baseline stop rules and engineering principles**, never a shared board (each person keeps a private decision board while GitHub, Linear, and Slack provide team-wide visibility).

1. **Commit team defaults under `.your-turn/` in your repository**:
   - **`.your-turn/stop-rules.md`** (optional): Repository-specific stop conditions (e.g., production migrations, auth/billing modules, release steps; symlinks pointing outside `.your-turn/` are ignored).
   - **`.your-turn/principles/`** (optional): Team engineering principles as `.md` files (either flat `.md` files or with an index `SKILL.md`).
2. **Precedence and monotonic safety floors**:
   - Overall precedence for principles and preferences is **Personal (`~/.config/your-turn/profile.md`) > Team (`.your-turn/`) > Bundled defaults**.
   - **Stop rules stack monotonically by policy (Bundled 4 conditions ⊆ Team `.your-turn/stop-rules.md` ⊆ Personal additions)**: repository `.your-turn/stop-rules.md` files are treated as additive above the 4 bundled stop conditions, and personal `profile.md` settings are treated as additive above team stop conditions (see [docs/architecture-and-formats.md#1-仕組みの内訳と強制手段の対応表](docs/architecture-and-formats.md#1-仕組みの内訳と強制手段の対応表) for the canonical enforcement boundary and trust model).
   - `session-start.sh` automatically injects `.your-turn/` rules at session start, and `skill-nudge.sh` prompts agents to read `.your-turn/stop-rules.md` and `.your-turn/principles/` before editing files in that repository.
3. **Onboarding team members**:
   - Members follow **[README.en.md#install](README.en.md#install)**. `/your-turn:setup` detects `.your-turn/` automatically and skips team-rule prompts.
4. **Graduating proven rules back to the team**:
   - When a rule tested in a member's `profile.md` proves effective — or when the team wants to revise a team-added stop condition based on measured adoption & reversal rates — open a PR to `.your-turn/` with `/your-turn:flow-retro` metrics (see [CONTRIBUTING.md](CONTRIBUTING.md#2-育ったルールの寄稿形式チーム初期値公開デフォルトへの卒業) for graduating rules).
5. <a id="non-engineer-onboarding"></a>**Onboarding non-engineer managers & teammates (engineer-assisted setup)**:
   - Unassisted terminal setup by non-engineers is intentionally out of scope: **an engineer assists the one-time setup** (installing the Plugin, connecting Slack / Chatwork / Linear / Google Calendar MCPs, and running `/your-turn:setup`).
   - Once `self-check.sh` reports `0` `[NG]` items and the board opens in the browser, daily operation requires **zero terminal commands**. Share the jargon-free one-page guide **[docs/daily-guide.en.md](docs/daily-guide.en.md)** (日本語: **[docs/daily-guide.md](docs/daily-guide.md)**).

<details>
<summary>Migrating from v1 (gh skill + manual settings.json hooks) (click to expand)</summary>

To avoid running duplicate skills and hooks alongside the Plugin, clean up legacy v1 entries during `/your-turn:setup` (your existing `boardUrl` and all cloud board data carry over as-is):

1. Remove legacy `board-guard.sh` and `skill-nudge.sh` entries from `hooks` in `~/.claude/settings.json`.
2. Remove legacy `ryusukeokimatsu/your-turn` skill folders from `~/.claude/skills/`.
3. Remove any sections copied from legacy example files in `~/.claude/CLAUDE.md` if no longer needed (or point to your custom rules section during `/your-turn:setup`).

</details>

<details>
<summary>Using with Codex CLI, Antigravity, or standalone Agent Skills (click to expand)</summary>

1. Clone this repository and symlink individual skills under `skills/*` (so existing skills in the target directory are preserved), or install via `gh skill`:
   - **Codex CLI**: Symlink `your-turn/skills/*` into `~/.agents/skills/`, and reference [skills/flow-board/references/stop-rules.md](skills/flow-board/references/stop-rules.md) (plus repo `.your-turn/stop-rules.md`) in `~/.codex/AGENTS.md`.
   - **Antigravity**: Symlink `your-turn/skills/*` into `~/.gemini/config/skills/`, and reference the same stop rules in `~/.gemini/config/AGENTS.md`.
   - **Via `gh skill`** (check for same-named skills before installing):
     ```bash
     for s in setup help flow-board flow-build flow-decide flow-pr-fix flow-pr-review flow-retro pair writing principles; do
       gh skill install ryusukeokimatsu/your-turn "$s" --agent claude-code --scope user
     done
     ```
2. Run the `setup` skill in a new session to create `~/.config/your-turn/config.json` and `profile.md` (Plugin hooks do not run automatically in standalone mode, and `self-check.sh` reports `[WARN]` for the hook item).

</details>

## Update

```bash
claude plugin update your-turn@your-turn
```

Pulls new releases when `version` in `plugin.json` advances. If `skills/flow-board/assets/board.html` was updated, ask your coordinator session to republish the board Artifact to pick up UI changes. When updating from v2.5.0 or v2.5.1, setups with no tone set or bare `default` return to standard prose immediately (while explicit `default (gal tone)` or custom adjustments are preserved), and running `/your-turn:setup` prompts existing default-tone users once whether to keep the gal tone or switch to standard prose.

<a id="pause-or-uninstall"></a>
## When You Stop (Exporting Calibration, Pausing & Uninstalling)

Your calibration assets (effective rules and adoption/reversal rate trends) are not locked inside the `claude.ai` Artifact — you can export and restore them locally at any time.

- **Export or restore your calibration bundle**:
  - **Effective rule-bundle snapshot**: Copies `~/.config/your-turn/`, personal skill overrides/diffs, and repository `.your-turn/` files into a portable directory with an integrity SHA-256 manifest (this rule bundle excludes raw reply histories; pass `--redact-url` when committing into a public dotfiles repo). Ask your Claude session to export/restore the bundle, or run the script directly:
    ```bash
    python3 <path-to-your-turn>/skills/flow-retro/scripts/calibration.py snapshot --out ~/dotfiles/your-turn-bundle
    # Restore into a fresh machine (defaults to ~/.config/your-turn and ~/.claude/skills):
    python3 <path-to-your-turn>/skills/flow-retro/scripts/calibration.py restore --bundle ~/dotfiles/your-turn-bundle
    ```
  - **Calibration digest**: Each `/your-turn:flow-retro` run updates a compact plain file (`calibration-digest.json` / `calibration-digest.md`) in your retrospectives folder containing only category- and proof-step-level adoption and reversal rates over time.
  - **Reply history export (optional)**: To export raw reply records (`replies.jsonl`) from your exported board `items` and `archive` folders (`read_db` with `out_dir`), run the following (contains raw reply text — save outside public repos, and run before deleting the cloud board if needed; add `--since YYYY-MM-DD` to filter by date):
    `python3 <path-to-your-turn>/skills/flow-retro/scripts/collect.py --replies-only --board <items-dir> --board <archive-dir> --out ~/your-turn-replies`
- **Pause temporarily (keeps config and board)**:
  Run `/plugin disable your-turn` inside Claude Code (re-enable anytime with `/plugin enable your-turn`).
- **Full uninstall**:
  1. If you also want to delete the cloud board Artifact, open `boardUrl` from `~/.config/your-turn/config.json` on `claude.ai` and delete it first (your exported rule bundle and `calibration-digest.*` remain intact as local Markdown / JSON files).
  2. `claude plugin uninstall your-turn@your-turn` (and optionally `claude plugin marketplace remove your-turn`).
  3. Keep `~/.config/your-turn/profile.md`, your exported bundle, and digests as plain files if desired, or remove all local state with `rm -rf ~/.config/your-turn ~/.local/state/your-turn ~/.local/state/board-guard ~/.local/state/skill-nudge`. **Nothing Plugin-specific remains in GitHub, Linear, Slack, or other upstream tools** (normal work artifacts you approved during use — PRs, comments, Issue updates — stay in their respective tools as usual).
