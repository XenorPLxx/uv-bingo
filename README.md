# UV Bingo

A Polish-language community bingo for UV o grach. Members sign in through a Discord `/bingo` command, submit predictions, and choose up to five predictions per event. Admins draw one shared 5×5 board and run it live with community suggestions.

## Stack

Ruby 4.0.10, Rails 8.1, PostgreSQL 17, Tailwind 4, Hotwire/Stimulus, Action Cable with Solid Cable, Kamal 2. Separate staging and production hosts follow Songbook's deployment conventions. The app and database are isolated from Songbook.

## Local development

```sh
bundle install
cp .envrc.local.example .envrc.local
# Start the dedicated database (only needed once):
docker run -d --name uv-bingo-dev-db \
  -e POSTGRES_USER=uv_bingo -e POSTGRES_PASSWORD=local-development-only \
  -p 127.0.0.1:5438:5432 -v uv-bingo-dev-data:/var/lib/postgresql/data postgres:17-alpine
set -a; source .envrc.local; set +a
bin/rails db:prepare db:seed
bin/dev
```

Open http://localhost:3100. Development/staging seeds create a clearly labeled rehearsal event with 30 example options and six synthetic voters. They never populate production automatically and are idempotent; real events are created in `/admin`. The production community trial is prepared explicitly with `script/prepare_trial.rb`.

For local manual testing, create a participant and a single-use token through `bin/rails console`, then open `/login?token=TOKEN`. Use a Discord ID in `ADMIN_DISCORD_IDS` for admin access. There is no development bypass endpoint in the app.

## Rules

- The test-event checkbox adds a public label only. It does not create sample options, hide the event, or change voting/draw rules.
- Multiple events can be open at once and are linked in the public event navigation. Each has its own dates, board and voting budget.
- Five vote slots per participant per event, enforced by PostgreSQL constraints and row locks.
- Adding an option and casting its first vote are one transaction.
- One vote per distinct option; participants can withdraw their own votes during the voting window and reuse the freed slots. Withdrawing never deletes the option, including a self-submitted one. Duplicate vote retries are idempotent.
- Submissions, votes, and withdrawals require `opens_at <= now < closes_at`, stored in UTC and displayed in the configured local time.
- Duplicate text is normalized with Unicode NFKC, whitespace squishing, and case folding. Invalid/duplicate submissions spend nothing.
- Disqualified options cannot receive more votes or enter the draw. Their existing votes can still be withdrawn by their owners during voting; the voter's ballot marks them as excluded with the admin's reason. Admin corrections require a reason and audit record.
- Before a draw, admins can merge two eligible proposals with a reason. The earlier proposal is always retained, whichever order they are picked in, so its author keeps the credit. The retained proposal keeps its text and receives the union of voters. A participant who voted for both gets exactly one slot back, reusable while voting is open. Merged source text and authorship remain in admin history, and old voting links resolve to the retained proposal. Merges cannot be undone or performed after the draw.
- Vote totals are public during voting. Signed-in participants can click a proposal's total to see who voted for it, in voting order; anonymous visitors see totals only. Proposals are ordered by descending vote count, with creation time and ID breaking display ties. Totals and ordering refresh as votes change; this display order does not affect the seeded draw tie-break.
- Draws require at least 25 eligible options with votes and a closed window. The top 25 qualify. Equal totals are ordered using seeded SHA-256 keys; the leading option occupies position 12 (center), and the remaining 24 are independently shuffled.
- Draws store the full eligible snapshot, SHA-256 digest, seed, algorithm version, ordered option IDs, actor and timestamp. Cell text is copied at draw time. Refreshing/replaying never generates another draw. Export is available from the board page.
- During live play, each participant has one changeable `?`/`X` proposal per cell revision, independent of their voting allowance. Admin marks advance the cell revision; older proposals stay in history but stop counting.
- Community counters are clickable `?`/`X` suggestions; colored buttons on the right are admin decisions. Clicking a selected mark again clears it. Both regular and presentation views support these actions inline, without confirmation or navigation; anonymous viewers see live counters and marks. A cell's number opens its details: the full text, the same controls and, for signed-in participants, who voted for it. On phones the board is a compact 5×5 grid and tapping a cell opens these details.
- Only official `X` marks complete rows, columns and diagonals. Archived events are read-only.
- Each newly completed line plays a short clip over the board for viewers watching live, also above an open cell dialog. Reloading the page does not replay it, and reduced-motion preferences skip it.
- Cells a signed-in participant voted for or proposed are marked with ✦. Once any cell is confirmed with `X`, signed-in participants see rankings by how many of their votes were confirmed and authors by how many of their proposals were. Equal scores share a rank; a merged proposal credits the author who proposed it first. Presentation mode leaves the rankings out.
- Votes and withdrawals are limited to 30 per minute per participant, new proposals to 10 and board suggestions to 30.
- Admins can open per-event lists of all votes and of voters with their choices from the event statistics, and a participant list with each account's votes and proposals per event. Withdrawn votes are not stored, so these lists show current votes only.
- **Podsumowanie** on an admin event page opens a fixed 1600×900 summary card for sharing on Discord: totals, the leader, top proposers, the free fields left before a draw is possible, and the current top 25 laid out as a board (leader in the center, the rest by votes, not the draw order). Capture it with DevTools' *Capture node screenshot* on `.summary-card`.
- Admins can permanently delete an event after reviewing its data counts and typing its exact slug. Deletion removes its options, votes, board, mark suggestions and audit history in one transaction; participant accounts and other events remain. Open viewers return to the homepage when the event disappears.

The draw record is reproducible, not an externally tamper-proof lottery. Database operators remain trusted.

## Discord

See [Discord setup](docs/discord.md). Runtime uses signed HTTP interactions, not a persistent Gateway connection. The bot token is needed for setup/registration and is not deployed into the Rails container. Participant sessions last 30 days; login tokens last 10 minutes and require an explicit POST confirmation so previews do not consume them. The quota follows the Discord account across devices.

Only configured `ADMIN_DISCORD_IDS` have admin permissions. The database stores Discord IDs and display names, votes, and gameplay history. Voters' display names are visible to other signed-in participants; Discord IDs are shown to admins only. No email, Discord password, or message history is collected. Local environment files, login token parameters, credentials, and backups are excluded from source control/build context as applicable.

## Testing

```sh
set -a; source .envrc.local; set +a
bin/rails test
SE_AVOID_STATS=true bin/rails test:system
bin/rubocop
bundle exec brakeman --quiet --no-pager
bin/bundler-audit
bin/importmap audit
```

Tests cover budget concurrency, voting boundaries, vote withdrawals and reused slots, duplicate handling, tie selection, repeated/concurrent draws, login token replay, Discord signatures, admin authorization, stale proposal revisions, staging Basic Auth, mobile layout, and updates between two browsers. Browser screenshots are written to `tmp/screenshots/`.

Use `mobile_viewport` in system tests for phone layouts. It sets Chrome device metrics and asserts the actual viewport dimensions; resizing the browser window alone stops at Chrome's minimum window width. Use `desktop_viewport` to clear device emulation when returning to desktop layouts.

## Deployment

See [operations](docs/operations.md). Staging: https://bingo.testing.xenor.ovh. Production: https://bingo.xenor.ovh.

```sh
bin/kamal-staging accessory boot db  # first deployment only
bin/deploy-staging-safe
bin/deploy-production-safe
```

Staging requires HTTP Basic Auth for pages, assets and WebSockets. The only exceptions are `GET/HEAD /up` and `POST /discord/interactions`; the latter independently requires Discord's valid signature and a fresh timestamp. Production has no staging Basic Auth, but participant/admin authorization still applies.

Production has independent database/session secrets. The existing Discord app is shared: its production endpoint handles community commands locally and relays signed commands from the private test server to staging. See [Discord setup](docs/discord.md) for installation and registration.
