# What is read and sent

Token Ledger has no server, no account and no analytics.

## Files it reads

| | Why |
|---|---|
| `~/.claude/projects`, `~/.config/claude/projects` | Token counts of Claude Code |
| `~/Library/Application Support/Claude` | Token counts of Cowork, and what the Claude desktop app has cached: recent chats, cloud sessions, plan limits. Cookies are not touched. |
| `~/.codex/sessions`, `~/.codex/archived_sessions` | Token counts of Codex |
| `~/.gemini/antigravity/conversations` | Token counts of Antigravity |
| `~/.gemini/antigravity/daemon` | Only with "Antigravity plan limits" turned on: the access token of the local Antigravity service |
| Folders you add yourself | Logs copied from other computers |

These files contain your conversations. The app takes token counts, model names, times, working folders and chat titles from them, and stores no message text. Older chats are estimated from their text in memory.

## What it stores

`~/Library/Application Support/TokenLedger`
- `ledger.sqlite`: the counts above. Usage already recorded stays there even after a provider deletes its old logs.
- `diagnostics.log`: status codes and field names of failed or changed requests.

If you sign in, macOS keeps the web sessions for this app like a browser would, separate from your real browser. "Sign out" deletes them. To remove everything, sign out, delete the folder and delete the app.

## Where it connects

| | When | What |
|---|---|---|
| `claude.ai` | After you sign in | Reads limits, the list of chats and cloud sessions, their usage, model calls and transcripts |
| `chatgpt.com` | After you sign in | Reads the daily usage percentages of Codex |
| The `codex` program on your Mac | If Codex is installed | Reads the account's daily token totals and limits. It uses its own sign-in, which this app never sees |
| `127.0.0.1` | With "Antigravity plan limits" turned on | Asks the running Antigravity app for the plan limits. Its token is read for each request, kept in memory, sent only to that process, and not through a proxy |
| `www.ecb.europa.eu` | If you pick a currency other than US dollars | Downloads the public list of exchange rates |

Requests to claude.ai and chatgpt.com only read. Signing in happens on the provider's own page in a window of this app. The app never reads what you type there.

The share card contains totals, product and model names and the chart. It never contains chat titles, account names or folders.
