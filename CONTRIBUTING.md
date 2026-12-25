# Contributing

```bash
swift test                                              # all tests, a few seconds
./scripts/build-app.sh --install                        # build and start the app
swift build -c release && .build/release/TokenLedger --demo   # try the app with made-up data
```

## Layout

| | |
|---|---|
| `Sources/LedgerCore` | Reading logs, prices, the database and all calculations. No UI. |
| `Sources/TokenLedger` | The menu bar app. `Panel` and `Windows` are views, `Web` holds the two sign-ins. |
| `Sources/ledger` | The command line tool. |
| `Localization` | One `Localizable.strings` per language. |

## Prices

Prices live in `ClaudePricing.swift`, `CodexPricing.swift` and `AntigravityScanner.swift`. Take them from the provider's own price page, update the date in the comment and raise `version` next to the table: stored amounts are then recomputed. A model without a price is listed in the app, never counted as free.

## Languages

1. Copy `Localization/en.lproj` to your language code and translate the right-hand side. Keep placeholders such as `%@`; use `%1$@` and `%2$@` to change their order.
2. Add the language to `Language` in `L10n.swift`.
3. Run `swift test`. It fails if a string is missing or a placeholder does not match.
4. Look at it: `.build/release/TokenLedger --render=out.png --strings=Localization --lang=de` (more options in `Dev/Render.swift`).

The translations other than English have not been reviewed by native speakers yet. Corrections are very welcome.

## When a provider changes something

`~/Library/Application Support/TokenLedger/diagnostics.log` records status codes and field names, never content. Quit the app and run `"build/Token Ledger.app/Contents/MacOS/TokenLedger" --probe` to sync once and see what came back.

Please never attach your database, your logs or an unedited screenshot of your own usage to an issue. `--demo` shows the same screens with made-up data.
