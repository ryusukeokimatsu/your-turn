# YOUR TURN!!! Daily Use

[日本語](daily-guide.md)

Day-to-day use happens on the Decision Page you bookmarked during setup and in your AI chat.

## 1. Starting Your Day

In chat, send "Let's start" or "Update". Your connected messages, tasks, calendar, and active worker sessions are checked, and your Decision Page refreshes.

## 2. What Arrives on Your Decision Page

The top section lists only the items you decide. Click an item to open:

- **What needs your call**: A one-sentence question
- **Recommendation & evidence**: The suggested choice and links to the material for your decision
- **Full message draft**: For actions that send to people, the exact outgoing text
- **Choice buttons**: The options you can pick

## 3. How to Reply

1. **An option works as is**: Click the option button and press `Save reply` (before sending or processing starts, you can cancel it with `Undo reply`).
2. **You want to add a note or condition**: Pick an option, type in the box, and press `Save reply`. If the note only adds context, the approved action proceeds; if it changes conditions or asks a question, the item is updated so you can pick again.
3. **Nothing to do, or already handled**: Pick `Won't do` or `Already done` and press `Save reply`. The source Issue or PR is checked before moving the item to DONE, and if your own Issue or PR is still open, you are asked whether to close it.
4. **Later**: Press `Put on hold` to move the item out of your active list.
5. **Something to say about a WAITING item**: Open the item, type in the box, and press `Save reply`. The item moves to REPLIED and returns to WAITING if it is still waiting after handling.
6. **After saving replies**: Press `Send to Claude (N)` under REPLIED, or send "Replied" in chat on views where the button is not shown. The button and "Replied" only signal the chat to start reading; the approval comes from the reply saved on the Decision Page.

## 4. Common Chat Phrases

- Check waiting items without refreshing the page: "What's the status?"
- Inspect a message or document: Paste the URL and say "Check this"
- Check how to operate the page: Press `Help` or `?` on your Decision Page

## Tips: Operating from Your Phone

- To open a locally served Decision Page from your phone, see [configuration.md](configuration.md). Save your replies on the page and send "Replied" in your remote terminal or chat.
- With Claude Code, run `claude remote-control --permission-mode auto` in a terminal on your computer to start a session accessible from `claude.ai/code` and from the Code tab in the Claude mobile app (`--permission-mode auto` lets automatic review decide whether each action may run; use it only in trusted folders).
