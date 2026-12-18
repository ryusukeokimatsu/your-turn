# YOUR TURN!!! Daily Use

[日本語](daily-guide.md)

Day-to-day use happens on the Decision Page you bookmarked during setup and in Claude Code chat.

## 1. Starting Your Day

In chat, send "Let's start" or "Update". Claude checks your connected messages, tasks, calendar, and active worker sessions, then refreshes your Decision Page.

## 2. What Arrives on Your Decision Page

The top section lists only the items you decide. Click an item to open:

- **What needs your call**: A one-sentence question
- **Recommendation & evidence**: The suggested choice and links to the sources Claude read
- **Full message draft**: For actions that send to people, the exact outgoing text
- **Choice buttons**: The options you can pick

## 3. How to Reply

1. **An option works as is**: Click the option button and press `Save reply` (before sending or processing starts, you can cancel it with `Undo reply`).
2. **You want to add a note or condition**: Pick an option, type in the box, and press `Save reply`. If the note is context or an evidence link, the approved action proceeds; if it changes conditions or asks a question, Claude updates the item so you can pick again.
3. **Nothing to do, or already handled**: Pick `Won't do` or `Already done` and press `Save reply`. Claude checks the source Issue or PR before moving the item to DONE, and asks whether to close your own Issue or PR if it is still open.
4. **Later**: Press `Put on hold` to move the item out of your active list.
5. **Something to say about a WAITING item**: Open the item, type in the box, and press `Save reply`. The item moves to REPLIED and returns to WAITING if it is still waiting after Claude handles it.
6. **After saving replies**: Press `Send to Claude (N)` under REPLIED, or send "Replied" in chat on views where the button is not shown. The button and "Replied" only signal Claude to start reading; the approval comes from the reply saved on the Decision Page.

## 4. Common Chat Phrases

- Check waiting items without refreshing the page: "What's the status?"
- Have Claude inspect a message or document: Paste the URL and say "Check this"
- Show usage and current settings: "How do I use YOUR TURN?" (pressing `Help` or `?` on your Decision Page opens the quick operation guide)

## Tips: Operating from Your Phone

- Run `claude remote-control --permission-mode auto` in a terminal on your computer to start a session accessible from `claude.ai/code` on your computer and from the Code tab in the Claude mobile app. On views where `Send to Claude` is not shown under REPLIED, save your replies on the Decision Page and send "Replied" in chat.
- `--permission-mode auto` delegates command approval to Claude Code's automatic review (`autoMode`). Human decision boundaries are governed by `profile.md` and Claude Code's `permissions` / `autoMode` (plus target repository Rulesets and CI), while items on your Decision Page proceed from your saved replies. Use it only in trusted folders.
