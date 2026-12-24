# The counter behind Valerie's usage numbers

People can opt in to being counted (off by default). This folder is everything that happens to the messages, and it runs at
`valerie-usage.cullenbaker.com`. You're welcome to have your own agent audit it.

- What is sent: `../src/usage.rs` (Mac), `../ios/ValerieKit/Sources/ValerieCore/Usage.swift` (iPhone and iPad).
- What is kept: `schema.sql`. Daily totals, and for people who chose an ID, that ID and the last day it was used (31 days at most).
  Also when somebody typed a wrong login on the owner's page, for a day, but not who.
- How users of a month are counted without knowing who is who: `active` in `worker.js`. Each message says how long ago the last one
  was, so a person counts on the first of their days in the month, and not again.

For the owner: open the address in a browser (the name and password are in `~/.config/valerie-usage-login`). Five wrong logins in
24 hours, from anybody, lock it until the oldest is a day old; to open it sooner, run
`npx wrangler d1 execute valerie-usage --remote --command "DELETE FROM tries"`. Test with
`node --test`, deploy with `npx wrangler deploy` (Node 22 or 24).
