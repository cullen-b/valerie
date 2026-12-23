# How well agents work in Valerie

Claude Code did 14 browser tasks with nothing but Valerie's tools, three times each, on 2026-12-23. It finished **42 of 42**.
A task took 31 seconds on average, 243,000 tokens (18,000 of them not read from the cache) and $0.12 at API prices.

| Task | Finished | Time | Tool calls | Tokens | Cost |
|---|---|---|---|---|---|
| Add five events to a web calendar | 3 of 3 | 12–20 s | 10 | 104k | $0.09 |
| Fill in a security review from a product's docs | 3 of 3 | 18–41 s | 13 | 155k | $0.10 |
| Book a flight for two, with seats together | 3 of 3 | 27–32 s | 21 | 298k | $0.15 |
| Find, configure and order the cheapest dock that fits | 3 of 3 | 46–54 s | 30 | 552k | $0.22 |
| Plan a meeting from an email, a directory and a calendar | 3 of 3 | 52–92 s | 37 | 529k | $0.20 |
| Find two articles and file a research note | 3 of 3 | 24–28 s | 23 | 238k | $0.11 |
| Triage a bug and close its duplicate | 3 of 3 | 31–32 s | 28 | 244k | $0.11 |
| Compare plans and submit a purchase request | 3 of 3 | 31–35 s | 26 | 207k | $0.11 |
| Reconcile 240 transactions | 3 of 3 | 18–20 s | 7 | 86k | $0.08 |
| Drag cards, edit cells, write a brief, replace a file | 3 of 3 | 33–48 s | 24 | 287k | $0.14 |
| Upgrade a plan, paying in a card form from another site | 3 of 3 | 19–20 s | 16 | 146k | $0.07 |
| Read a chart and book a desk on a floor plan | 3 of 3 | 15–20 s | 11 | 153k | $0.09 |
| Sign in with a second factor, rotate a key, revoke a token | 3 of 3 | 25–30 s | 19 | 231k | $0.09 |
| Check an outage policy and send the right failover | 3 of 3 | 20–37 s | 15 | 167k | $0.09 |

Tool calls, tokens and cost are averages. Tokens count everything, also what the model read again from its cache.

## How it was measured

- **Tasks:** the 14 local tasks in the benchmark of [Ardia](https://ardia.dev/benchmarks), another browser. Each runs on made-up
  sites on the same computer, and the site itself checks the result, not the agent.
- **Agent:** Claude Code 2.1.352 with Claude Sonnet 5.5, connected to Valerie over MCP. Its only other tool was the search that
  loads those; it had no shell and no files.
- **Browser:** a hidden test copy of Valerie, with the code of 0.1.893, on an M4 MacBook Pro with 16 GB. Something else was
  compiling on that Mac all along, so the times are on the slow side.
- **Settings:** the defaults, except `mcp.ask_before_paying: false` and `mcp.new_programs: allow`. Normally Valerie asks you before
  a new program uses it and before an agent pays for something, and nobody was there to answer.

## What it doesn't show

- **We fixed Valerie with these tasks.** The first round, before 0.1.893, finished 12 of 14. One failure was a mistake in our test.
  The other was real: agents couldn't fill in a form from another site. That round also showed that Valerie left out some
  forms and could send a key to the wrong tab. All of that is fixed, for every site, but a fresh set of tasks would be a harder test.
- **It isn't a comparison with Ardia.** We haven't run Ardia on these tasks with this agent, and the numbers it publishes are for
  other tasks.
- **Made-up sites are kinder than real ones.** They have no CAPTCHAs, few pop-ups and quick servers.
- Three rounds is a small number, and one model from one company.
