# How it is calculated

Every amount is a number of tokens times the public API list price, or a list-price cost that the provider reports itself. Subscription discounts, taxes and batch prices play no role.

## Claude

**On this Mac.** Claude Code writes the usage of every request to its logs. The same request can appear many times, because one message spans several lines and resuming or forking a session copies whole stretches. Requests are therefore counted once per message id, and the line with the largest output wins.

**In the cloud and in chats.** Cloud sessions and newer chats both run in a background session, and Claude keeps a running cost at list price for it. That number only moves when a round ends or a new worker takes over. A round can run for hours with many subagents, so the app also reads the single model calls of a session and adds up those since the last official total. They are marked as estimated and give way to the official number as soon as it moves. In a test with 489 calls, most of them by subagents, the sum was within 1% of what Claude reported afterwards; of 12 shorter rounds, 9 were within 5%, and the misses were mostly rounds under a dollar. Most calls come without a final output count, so output is counted from the text.

The calls also decide on which hour, day and model the official cost falls. For the time before the app first read a session, a replay of the chat's text does that; the total is not affected.

**Older chats** have no background session. The app replays them from their text: how often the model must have been called, with how much context. Subagents do not appear in a transcript, so this tends to be too low.

**Other devices.** The weekly limit is the only number that covers all devices. The app learns from periods with mostly local usage how many dollars 1% is worth, separately for Fable and for other models, and then checks whether this Mac, the cloud and chats explain the limit. What is left is shown as an estimate. Small amounts cannot be told apart from rounding.

## Codex

**On this Mac.** A forked session rewrites the whole history of its parent with new times, so files cannot simply be added up. The running total plus the size of a request identify it, and it counts once across all logs. Logs that Codex has compressed are included.

- Requests with more than 272,000 input tokens cost the long-context rate.
- Fast requests cost the fast rate.
- A log names the model that was asked for. If the account shows that the server used its successor that day, the successor's price applies.

**Other devices.** After signing in to ChatGPT, the usage page gives a percentage per day and model for the whole account. Nobody publishes what 1% is worth, and it changes. The app calibrates it on days when nearly all usage happened on this Mac and starts over when the ratio jumps. In our tests such days agreed within about 10%.

- The page caps a day at 100%. Busier days are filled in from the days around them and marked as estimated.
- It goes back about 90 days. Before that, only the number of tokens per day is known. Those days are priced at the local average, corrected by how far both methods are apart where they overlap. This can be off by a third.
- The long-context surcharge is not included, because nothing shows whether other devices made such requests. The real figure can be noticeably higher.

## Antigravity

Every generation is stored on your Mac with its token counts. Small helper requests, such as naming a conversation, are not recorded and cannot be counted.

Usage on other devices is not shown. Google only reports which percentage of the quota is left, without the plan or the models, and any amount derived from that could be wrong by a factor of three or more.

## All time

The total starts at the oldest record the app could find, and the panel shows that date. Claude Code deletes old logs after a while, so usage from before you installed the app may be missing. Whatever has been read once is kept.

## Currencies

Amounts are calculated in US dollars and converted for display with the latest daily reference rate of the European Central Bank. The past is not converted at past rates.
