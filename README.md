# Claude Dashboard

A small floating pill that shows what your **Claude desktop** sessions (the Code tab) are doing, and lets you type to them without opening Claude.

> Unofficial. Not made by or affiliated with Anthropic. It reads files that Claude desktop keeps on your computer; their format is not a public API and may change.

| Mac | Windows (beta) |
| --- | --- |
| ![Mac card list](docs/mac/cards.png) | ![Windows card list](docs/windows/cards.png) |

## What it does

- **The pill** stays on top of your other windows and shows live counts: green for *working*, orange for *needs you*, red for *to ship*. Drag it anywhere; it remembers where.
- **Click the pill** to see one card per session. Working and waiting sessions come first; idle ones fold into an *Idle* row.
- **Type to a session** from its card. The reply to your message shows in the card. Your message starts with a line saying who typed it (“From Dana, typed in Claude Dashboard:”).
- **Quick replies:** *Continue*, *Yes, go ahead*, *Commit it* and *Merge it*, each one tap.
- **Red cards** mark work that still needs a merge, deploy, push or pull request (from what the session last said, or from what it is waiting to run). Idle sessions are never red.
- **Just finished:** a session that stops working shows a blue *Just finished* card for five minutes, so it doesn't vanish into *Idle* unnoticed.
- **A silent alert:** the pill flashes and bounces orange when a session starts needing you. No sounds.
- **Pins** keep the sessions you care about at the top, even when idle.
- **Search** sessions by name or project folder.
- **+** starts a new Claude session in a recent project folder, or one you choose.
- **Needs-you cards never answer for you.** Permission prompts and questions are answered in Claude: the card opens that exact session there.

![An opened card](docs/mac/cards-open.png)

## Install

### Mac (macOS 14 or later)

Download `Claude-Dashboard-mac.zip` from [Releases](../../releases), unzip it and move **Claude Dashboard.app** to Applications. The app is not notarized, so the first time, right-click it and choose **Open**.

Or build it yourself with the Command Line Tools (no Xcode needed):

```bash
cd mac
./test.sh                 # runs the tests
scripts/build_app.sh      # builds dist/Claude Dashboard.app
```

To start it at login: System Settings → General → Login Items → add Claude Dashboard.

### Windows (beta)

Download `Claude-Dashboard-Setup-<version>.exe` (installer) or the portable `.exe` from [Releases](../../releases). Right-click the tray icon for *Start at login* and *Quit*.

**Beta:** the Windows version has not yet been tried against Claude desktop on Windows. It reads the same files in `%USERPROFILE%\.claude`, and should show your sessions and open them in Claude. Sending messages from the widget depends on how Claude for Windows exposes its message channel; if it can't, the card says so and offers to open the session in Claude. Reports are welcome in [Issues](../../issues).

The Windows version is an Electron app and also runs on Mac and Linux:

```bash
cd windows
npm install
npm test
npm start
```

## How it works

- Sessions: `~/.claude/sessions/<pid>.json` (read only). A file counts only while its process is alive and started when the file says, so a reused process number is never mistaken for a session.
- Replies and questions: the end of `~/.claude/projects/<folder>/<sessionId>.jsonl`.
- Opening a session: `claude://code/continue?session=<id>`; a new session: `claude://code/new?folder=<folder>` (the link Claude's own *New Claude Code Session Here* action uses).
- Sending: right before each message it re-reads the session file and checks the session id, the process and its start time. Then it sends over the session's own local message socket, using the session's key file. Claude marks the message as coming from another session, and such a message can never approve a prompt.

## Privacy

Nothing leaves your computer: no network calls, no accounts, no analytics. The app only reads Claude's files, except for the messages you choose to send to your own sessions.

## Project layout

```
mac/       Swift + SwiftUI app (DashboardCore library with tests, ClaudeDashboard app)
windows/   Electron app for Windows (also runs on Mac and Linux), with tests
docs/      screenshots, made from sample data
```

## License

MIT, see [LICENSE](LICENSE).
