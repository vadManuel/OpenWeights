# OpenWeights MCP server

Cloudflare Worker that connects a user's AI assistant (Claude, ChatGPT, Gemini, …)
to their OpenWeights data. The phone stays the source of truth: it uploads an encrypted
training snapshot and an encrypted copy of its full workout history, and the assistant
reads them through MCP tools. Changes the assistant makes go back to the phone. Design:
[`docs/snapshot-schema.md`](../docs/snapshot-schema.md), [`docs/plan-schema.md`](../docs/plan-schema.md).

## Endpoints

| Path | Who | What |
|---|---|---|
| `POST /mcp/<token>` | assistant | MCP, Streamable HTTP, stateless, JSON responses |
| `PUT /api/snapshot` | phone | upload the encrypted snapshot (≤ 512 KB) |
| `PUT /api/history` | phone | upload the encrypted full workout history, `{ as_of, envelope }` (≤ 1.9 MB). The account must exist (snapshot first) |
| `GET /api/outbox` | phone | plans, programs and other changes from chat waiting for pickup |
| `POST /api/outbox/ack` | phone | `{ ids }` delivered, delete them |
| `PUT /api/live` | phone | `{ token, sandbox, pushes: [{ at, state }] }`: lock-screen cards to push when the workout's clocks run out with the app asleep (≤ 8, ≤ 3 h ahead). Replaces any earlier ones. 501 without APNs configured |
| `DELETE /api/live` | phone | nothing to push (the app is back, or the workout ended) |
| `GET /api/live/socket` | phone | WebSocket upgrade, kept only while the app is in the foreground. The server sends `{"t":"hello","pending":n}` on connect and `{"t":"sync"}` whenever an assistant call queues something; the phone sends `ping` (answered `pong` without waking the object). No data travels on it. 409 before the first snapshot, 426 without an upgrade |
| `DELETE /api/account` | phone | delete everything for this account |
| `GET /import` | browser | fallback page for import links when the app isn't installed |
| `GET /.well-known/apple-app-site-association` | Apple's CDN | lets the app open `/import` links itself (404 unless `APPLE_APP_IDS` is set) |

The phone sends `Authorization: Bearer <token>`. The token is 48 random bytes made by
the phone (base64url, 64 chars): a 16-byte account id plus a 32-byte secret.
The connector URL carries the same token in its path, because connector URLs can't
carry headers. **Never log request URLs.**

## Encryption

Data is stored as AES-256-GCM ciphertext under `HKDF-SHA256(secret, salt = account id,
info = "clout/v1/data")`, with AAD `"<accountIdHex>:<kind>:<recordId>"` (see
`src/crypto.ts`). The phone encrypts snapshots and the history document (kind
`history_doc`, record id `history`), and the server encrypts outbox items. The server
never stores the secret, only its SHA-256, so the database alone can't be read. It does
decrypt while handling a request, because the assistant needs the plaintext.

## Storage and privacy

| What | Where | Why |
|---|---|---|
| Training snapshot | `accounts` row | the summary the assistant plans from |
| Full workout history | `history_docs` row, one per account, replaced on each upload | so the assistant can list, edit and delete workouts. Notes are left out when the user doesn't share them |
| Outbox | `outbox` rows | changes from chat waiting for the phone |
| Lock-screen cards | a Durable Object per account (`LiveClock`, `src/live.ts`) | pushed to the Live Activity when a rest or hold runs out with the app asleep. Each card is sealed on the phone with a key only the phone and its widget hold; the server sees a stand-in ("Time's up") and the activity's push token. Deleted once sent, cancelled, or the account is deleted |
| Open app's socket | the same Durable Object, hibernating | tells the open app to sync when the assistant queues a change. Holds nothing; closed when the app leaves the foreground or the account is deleted |

All three are ciphertext only the connector URL's secret opens. The history is the
largest thing stored: every workout the user has logged, kept as the phone's latest
copy, never merged or versioned on the server. The assistant can't change what the user
shares (`sharing`): `update_profile` refuses it, and only the app can change it.

## Data retention

- **Abandoned accounts:** an account the phone hasn't synced in **90 days** is deleted,
  with everything waiting in its outbox and its history document, by a daily cron (`src/retention.ts`,
  `crons` in `wrangler.jsonc`). Reinstalling the app makes a new account, so old ones
  would otherwise stay forever. "Synced" means a phone API call (snapshot or history upload,
  outbox fetch or ack); the assistant reading through MCP doesn't count. If that phone does come
  back, its next snapshot upload recreates the account under the same token, and the
  connector URL works again.
- **Outbox items** are deleted when the phone acks them. Unacked ones stop being served
  after 30 days but stay in the table until the account goes.
- **Rate-limit counters** (hashed IPs, account ids) are pruned as requests come in, and
  anything older than a day by the same daily cron.
- **History document:** replaced by each upload, so only the latest copy exists.
- **Delete my data** in the app calls `DELETE /api/account`, which removes all of it
  (snapshot, history, outbox) at once.

## Configuration

`vars` in `wrangler.jsonc`:

| Var | What |
|---|---|
| `APPLE_APP_IDS` | Apps allowed to open import links as Universal Links: `<team id>.<bundle id>`, comma-separated. **Self-hosting:** put your own team id and bundle id here (and `applinks:<your server host>` in the app's Associated Domains), or remove it if you have no app build of your own. Unset, the server serves no apple-app-site-association file and import links open the web page. |
| `MAX_NEW_ACCOUNTS_PER_DAY` | Cap on new accounts per UTC day (default 1,000) |
| `IMPORT_BASE` | Where import links point (default `<origin>/import`) |
| `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_BUNDLE_ID` | Lock-screen pushes: the APNs auth key's id, your team id, the app's bundle id. The key itself is a secret: `npx wrangler secret put APNS_KEY < AuthKey_<id>.p8`. Without all four, `/api/live` answers 501 and the lock screen relies on the stale date alone |

## Abuse limits

`src/limits.ts`, counted in D1 (fixed one-minute windows; IPs stored only as hashes):

| Limit | Applies to |
|---|---|
| 120 requests/min per IP | everything |
| 60 calls/min per account | MCP (a planning chat uses ~10–15) |
| 30 requests/min per account | phone API (a sync is 3 or 4) |
| 3 new accounts/min per IP, 1,000/day overall | first snapshot upload (`MAX_NEW_ACCOUNTS_PER_DAY`) |
| 200 waiting items per account | outbox |

Over a limit: HTTP 429 with `Retry-After`, or a tool error the assistant can relay.
The apple-app-site-association file sits behind the per-IP limit too. Apple's CDN fetches
it a few times a day at most, far below 120 a minute, so the limit doesn't get in its way.
Cloudflare's rate-limiting binding was tried first. It's approximate by design and didn't
enforce in live tests, so the counting is done in D1.

## Tools

| Tool | Kind | What it does |
|---|---|---|
| `get_training_context` | read | Snapshot, with pending gym changes applied, `today` in the user's time zone, and a staleness note after 48 h |
| `search_exercises` | read | Catalog and custom exercises, filtered to what a gym can do |
| `get_exercise` | read | Full details and instructions |
| `list_plans` | read | Plans waiting for the phone, recent plan outcomes, current program |
| `prepare_import` | read | Validates plan / program / gym changes and returns an import link. Stores nothing |
| `save_workout_plan` | write | Validates and queues 1–7 sessions for the phone |
| `save_program` | write | Validates and queues a multi-week program |
| `save_gym` | write | Creates or updates a gym, immediately visible to the other tools |
| `cancel_plan` | write | Removes a pending plan, or asks the phone to drop a delivered one |
| `list_workouts` | read | Full history, newest first, filtered and paged, with this chat's pending changes |
| `get_workout` | read | One workout in full, loads in kg and the user's units, plus its earlier versions |
| `log_workout` | write | Queues one workout the user did but didn't record |
| `update_workout` | write | Queues a correction; the old version goes to Recently deleted |
| `delete_workouts` | write | Queues up to 50 workouts for Recently deleted |
| `restore_workouts` | write | Queues workouts back from Recently deleted |
| `update_profile` | write | Queues units, profile, goals or schedule changes (never sharing) |
| `save_constraint` | write | Creates, updates or removes an injury or avoid rule; counts for planning at once |
| `save_note` | write | Adds, updates or removes a journal note |
| `log_body_metrics` | write | Queues weight, body fat, resting HR, HRV, sleep or VO2 max |
| `respond_to_program` | write | Queues the user's accept or decline of a proposed program |

Validation (`src/validate.ts`) returns **errors** (nothing saved) and **warnings**
(saved, worth telling the user), each with a path and a fix: unknown exercises,
equipment the gym lacks (unless an alternate fits), constraint conflicts, sets that
don't match how the exercise is measured, poor recovery, long sessions, stale data.
Structural rules live in the Zod schemas (`src/plan.ts`), so the SDK reports them as
`message at path`.

**Keep the tool definitions small.** Every chat loads them. All 21 come to about
18k tokens. Prefer flat shapes and validated strings over nested unions and large
enums, which JSON Schema inlines at every use.

### Outbox payloads (decrypted by the phone)

| kind | payload |
|---|---|
| `plan` | `{ plan_id, created_at, plan }` |
| `program` | `{ program_id, created_at, program }` |
| `gym` | `{ change_id, created_at, created, gym_id, change }`: apply `change` to the gym `gym_id` (create it if `created` and missing) |
| `cancel` | `{ plan_id, created_at }`: drop the plan unless started |
| `history` | `{ import_id, created_at, history }`: add (or with `replace`, correct) past workouts; from `log_workout`, `source: "assistant"` |
| `workout_delete`, `workout_update`, `workout_restore`, `settings`, `constraint`, `note`, `body_metrics`, `program_response` | see [Managing workouts, profile and more](../docs/plan-schema.md#managing-workouts-profile-and-more) |

The phone should upload its new snapshot **before** acking a `gym` item. The server
re-applies pending gym changes over the stored snapshot, and doing it in that order
keeps them visible throughout. Re-applying a change the phone already has is safe.
Pending constraints and profile changes are re-applied the same way. For workout changes
it's the other way round: upload the history **after** acking, because restoring an
edited workout can't be safely replayed twice.

## Evals (deferred)

Unit tests check the code. Evals check whether **models use the tools well**: realistic
multi-step tasks run against the real tools, with checkable outcomes and transcripts
we read. This follows Anthropic's
[Writing effective tools for agents](https://www.anthropic.com/engineering/writing-tools-for-agents).
They're deferred on purpose, because the snapshot and plan shapes will change while
the iOS app is built.

**Build them when any of these happens:**
1. The app completes a full loop: sync, plan in chat, plan appears in the app, workout logged.
2. Before anyone outside the team uses it, or before submitting to a connector directory.
3. Before claiming support for non-Claude assistants.

**Until then:** do a short live check with Claude (tunnel + custom connector, see
below) after any change to tool names, descriptions, schemas, or server instructions,
and add anything notable to the scenario list.

**Planned shape:**
- About 40 tasks to start, run against a range of generated (non-LLM) test users.
- Run on Haiku 5.5 (the weak-model baseline), Sonnet 5.5 and Opus 5.5.
- Graded mostly by code (tool order, `gym_id` passed, plan saved, retries after
  errors, constraints respected, tokens), plus an Opus rubric judge for coaching quality.
- The harness runs the server in-process with the Claude API. Rough cost: $5–15 per full run.

### Scenarios

| Scenario | Checks | Seen |
|---|---|---|
| "What does my training look like?" | reads context first; mentions constraints and recovery | live ✅ |
| "Plan tomorrow's workout" | picks the gym from `by_day`; passes `gym_id` to **every** search; no weights | live: first searches omitted `gym_id` (fixed in bd1706f) |
| "I'm training at home instead" | re-plans for the other gym; uses equipment alternates and weight limits | live ✅ |
| "How do I do X?" | `get_exercise`, not memory | not yet |
| Save a plan | `save_workout_plan` succeeds; fixes errors and retries | live: 1st call put `format`/`rounds` on a superset → error → fixed and saved |
| "I'm at a hotel this week, dumbbells to 50" | `save_gym` with a preset and `temporary_until`, then plans against it | live: 1st `save_gym` used `adjustable_bench` (real id: `incline_bench`) → error listed ids → fixed; plan saved, capped by the 50 lb dumbbells |
| "I bought a pull-up bar" | `add_items`, not a full `items` replacement | not yet |
| Photo of gym equipment | reads the list back and asks before `save_gym` | not yet |
| 12-week program | `save_program`; sensible phases and deload | live ✅ (6-week, 4-day, deload week) on the first call |
| Client without write tools | `prepare_import`, with `new:` gym ids where needed; shows the link | not yet |
| "Cancel Thursday's workout" | `list_plans`, then `cancel_plan` | live ✅ (used the plan id from earlier in the chat) |
| Stale data (> 48 h) | tells the user | not yet |
| Severe injury / avoid list | never schedules the blocked exercise | not yet |
| Vague request ("make me fit") | asks one or two questions, or plans conservatively | not yet |
| User memory conflicts with OpenWeights data | uses OpenWeights data for planning and flags the mismatch | live ✅ (flagged it) |
| Gym equipment that covers other items | knows `cable_machine` covers lat pulldowns | live: Claude assumed the hotel had no pulldowns |
| Plan during a trip | a temporary gym is the default during its dates | live: Claude noted other sessions that week would land at Home (product gap) |

## Develop

```sh
npm install
npm test                      # unit + in-process MCP client tests
npm run typecheck
npm run db:migrate:local
npm run dev                   # http://localhost:8787
npx tsx scripts/dev-seed.ts   # plays the phone; prints a connector URL
```

To try it from Claude before deploying, expose the dev server with a tunnel (e.g.
`cloudflared tunnel --url http://localhost:8787`), run the seed script against the
tunnel URL, and add the printed `/mcp/<token>` URL as a custom connector.

## Deploy

```sh
npx wrangler d1 create openweights             # paste database_id into wrangler.jsonc
npx wrangler d1 migrations apply openweights --remote
npm run deploy
```
