# YOUR TURN!!! One-Page Guide

[日本語](daily-guide.md)

Day-to-day use runs entirely in the browser Decision Page bookmarked during setup and Claude Code chat without opening a command line.

## 1. Starting Your Day

Open Claude Code chat and send "Let's start" or "Update". Claude scans your connected messages, tasks, and calendar and refreshes your Decision Page.

## 2. What Arrives on Your Decision Page

Click any item in the top section to open everything needed to decide on the spot:

- **What needs your call**: A one-sentence question
- **Recommendation, sources & risks**: The suggested choice, direct links to the underlying threads or documents, and noted risks
- **Full message draft**: Whenever approval sends a message or comment, the exact outgoing text is shown inside the item
- **Choice buttons**: Clear options you can click directly

## 3. How to Reply

1. **Approve an option**: Click an option button, optionally type a short note in the text box, and press `Save reply`.
2. **Skip or mark already handled**: Pick `Won't do` or `Already done` and press `Save reply`. Claude checks the source Issue or PR before moving the item to DONE, and asks whether to close your own Issue or PR if it is still open.
3. **Defer for later**: Press `Put on hold` to move the item out of your active list until you are ready.
4. **Say something about a WAITING item**: Open the item, type in the box, and press `Save reply` (for example, "please nudge them" or "this changed"). The note moves under REPLIED, and the item goes back to WAITING after Claude handles it.
5. **Execute saved replies**: Press `Send to Claude (N)` under REPLIED, or return to Claude Code chat and send "Replied" once. Outbound messages to people and merges or deployments run only when you have approved them, and Claude reports back what completed.

## 4. Common Chat Phrases

- Check current items without refreshing the page: "What's the status?"
- Ask Claude to inspect a link: Paste the URL and say "Check this"
- Show quick help in chat: "How do I use YOUR TURN?" (you can also press `Help` or `?` anytime on your Decision Page)

## Tips: Operating from Your Phone

- This is an optional setup for driving sessions while away from your desk, and Rex is recommended as a remotely accessible terminal. Run `claude rc --permission-mode auto` in a terminal on your computer to create a session connected through Remote Control. You can operate that same session from either your computer or the Claude app on your phone, where it appears in the session list under the Code tab. Your Decision Page works the same way. If anything happens to the session, you can restart it remotely through Rex.
- `--permission-mode auto` lets Claude Code's automatic classifier judge operations instead of asking every time, while plugin stop-gate hooks run first and still block unapproved merges, force pushes, major deployments, and outbound messages or posts to people. Unlisted commands, local deletions, ordinary edits or pushes, scope or policy judgments, and unexpected hook errors are outside the plugin's stop-gate hooks and rely on Claude Code's `auto` mode judgment instead, so use it only in trusted folders.
