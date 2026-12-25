<div align="center">

<img src="docs/images/icon.png" width="128" alt="">

# Token Ledger

**What your AI subscriptions would cost at API prices.**

A macOS menu bar app for Claude, Codex and Antigravity. Everything stays on your Mac.

English · [简体中文](README.zh-Hans.md)

<img src="docs/images/panel.png" width="400" alt="The panel in light mode, with demo data"> <img src="docs/images/panel-dark.png" width="400" alt="The panel in dark mode, with demo data">

</div>

You pay a flat price per month. Token Ledger shows what the same tokens would have cost at the public API list price: today, the last 7 days, the last 30 days and since your first log.

- **Reads the logs you already have.** Claude Code, Codex and Antigravity record real token counts on your Mac. There is nothing to set up.
- **Counts chats and other devices.** Optional sign-ins add claude.ai chats, Claude Code in the cloud, and Codex on your other computers.
- **Says what it does not know.** Measured, reported and estimated amounts are kept apart. Estimates are labeled and can be turned off.
- **Shows your plan limits** next to the money: five-hour and weekly limits, and when they reset.
- **Makes a card worth sharing**, without chat titles or account names.
- **Speaks 11 languages** and about 30 currencies, with dates and numbers in the format of your region.

<div align="center"><img src="docs/images/share.png" width="360" alt="A share card, with demo data"></div>

## Install

You need macOS 15 or later and Xcode 26 or later. There is no signed download yet, so build it yourself:

```bash
./scripts/build-app.sh --install
```

This puts **Token Ledger** into `~/Applications` and starts it. Look for the gauge with the dollar sign in the menu bar.

The app has been tested on macOS 27 on Apple silicon. It also builds for macOS 15 and Intel, but nobody has tried those yet. Reports are welcome.

## Where the numbers come from

| | Source | Quality |
|---|---|---|
| Claude Code, Cowork | Token counts in the local logs, at list price | Measured |
| Claude Code in the cloud, newer chats | The list-price cost that Claude reports per session (sign-in). A round that is still running is added up from its single calls | Reported, running rounds estimated |
| Older chats | Replayed from their text | Estimated |
| Claude on other devices | Weekly limit minus everything explained above | Estimated |
| Codex | Token counts in the local logs, at list price | Measured |
| Codex on other devices | The account's usage minus this Mac (sign-in for the last 90 days) | About 10% off, older days estimated |
| Antigravity | Token counts in the local conversation databases, at list price | Measured |

[How it is calculated](docs/ACCURACY.md) has the details, including what is missing.

## Privacy

No account, no analytics, no server. Usage data lives in `~/Library/Application Support/TokenLedger` and nowhere else. The app talks to claude.ai and chatgpt.com only after you sign in to them, and to the European Central Bank only if you pick a currency other than the US dollar. [What is read and sent](docs/PRIVACY.md) lists every file and address.

## Terminal

The same numbers without the app:

```bash
swift run -c release ledger --days=7 --daily
swift run -c release ledger --help
```

## Contributing

New prices, new languages and fixes for changed log formats are the most useful contributions. See [CONTRIBUTING.md](CONTRIBUTING.md).

## Good to know

Token Ledger is an independent project. It is not affiliated with or endorsed by Anthropic, OpenAI or Google, and all product names belong to their owners. The amounts are a comparison with list prices, not a bill.

The log formats and the account pages are not documented interfaces. They can change at any time, and a number may be missing until the app catches up. Check that using them fits the terms of your provider.

[MIT License](LICENSE)
