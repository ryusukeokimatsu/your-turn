# YOUR TURN!!! Daily Use

[日本語](daily-guide.md)

Day-to-day use happens on the Decision Page you bookmarked during setup and in Claude Code chat.

## 1. Starting Your Day

In chat, send "Let's start" or "Update". Claude scans your connected messages, tasks, and calendar and refreshes your Decision Page.

## 2. What Arrives on Your Decision Page

The top section lists only the items you decide. Click an item to open:

- **What needs your call**: A one-sentence question
- **Recommendation & reasons**: The suggested choice, links to the sources Claude read, and noted risks
- **Full message draft**: For actions that send to people, the exact outgoing text
- **Choice buttons**: The options you can pick

## 3. How to Reply

1. **An option works as is**: Click the option button and press `Save reply`.
2. **You want to add a condition or change**: Type it in the box, then press `Save reply`. A reply with a note does not run the approved action in that round. Claude reads the note and re-asks the item, so pick again (a note that contains only an evidence link you configured counts as no note).
3. **Nothing to do, or already handled**: Pick `Won't do` or `Already done` and press `Save reply`. Claude checks the source Issue or PR before moving the item to DONE, and asks whether to close your own Issue or PR if it is still open.
4. **Later**: Press `Put on hold` to move the item out of your active list.
5. **Something to say about a WAITING item**: Open the item, type in the box, and press `Save reply` (for example, "please nudge them" or "this changed"). The item moves to REPLIED and returns to WAITING after Claude handles it.
6. **After saving replies**: Press `Send to Claude (N)` under REPLIED, or send "Replied" in chat. Items sent with the button show under PROCESSING and are locked (no reply, undo, or resend) until Claude finishes; if it takes over 15 minutes, `Release` unlocks them. The button and "Replied" only signal Claude to start reading; the approval is the reply you saved on the Decision Page. Messages to people and merges or deployments run only when you approved them, and Claude reports what completed.

## 4. Common Chat Phrases

- See what is waiting without refreshing the page: "What's the status?"
- Have Claude look at a message or document: Paste the URL and say "Check this"
- Show how to use it: "How do I use YOUR TURN?" (or press `Help` or `?` on your Decision Page)

## Tips: Operating from Your Phone

- Run `claude remote-control --permission-mode auto` in a terminal on your computer to create a session connected through Remote Control. You can operate that session from your computer or from the session list under the Code tab in the Claude app on your phone. Your Decision Page also works on your phone.
- `--permission-mode auto` lets Claude Code's automatic review decide whether operations may run. Merges, force pushes, major deployments, and messages or posts to people proceed only when approved on your Decision Page. Anything not on the page stops at an on-the-spot confirmation (how auto mode treats that confirmation follows Claude Code's own behavior). Ordinary file edits, pushes, and local deletions are left to the automatic review, so use it only in trusted folders.
