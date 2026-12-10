# OpenWeights 🏋️

**Open weights, for the rest of us.**
A workout tracker where your AI assistant is the coach and your phone keeps the data.

You log lifts on your iPhone. Your assistant (Claude, or any assistant that speaks
[MCP](https://modelcontextprotocol.io)) reads a summary, plans your next session, and
sends it back to the app. The app works out the weights from what you actually lifted
and what your gym actually has. No subscription, no ads, and your history stays yours.

```
 iPhone (your data)  ──encrypted summary──►  tiny server  ◄──MCP──  your assistant
        ▲                                         │
        └─────────── plans, programs, gyms ◄──────┘
```

## What it does

- **Plans from chat.** "Plan tomorrow's workout." "I'm at a hotel next week with dumbbells up to 50 lb." "Build me a 6-week strength block."
- **Weights you can actually load.** Plans say *5 reps @ RPE 8*; the app turns that into a real weight from your history and rounds it to your plates and dumbbells.
- **Knows your gyms.** Home garage, work gym, hotel, park. Each workout only uses equipment that gym has.
- **Respects your body.** Injuries and "never again" exercises are enforced by the server, not just mentioned to the model.
- **Bring your history, take it with you.** Give your assistant a Fitbod, Strong or Hevy export and it imports the workouts. Settings → *Export everything* gives you one JSON file (and a CSV of every set).
- **See it working.** A Progress tab: workouts per week, an estimated 1-rep max trend for every lift, and work sets per muscle against the common 10–20 a week.
- **Plans bend.** Swap any exercise mid-workout for one your gym can do; the weight comes from your history with the new one.
- **Backed up.** The whole app (history, gyms, plans, settings, your assistant connection) backs up to your own private iCloud and restores on a new phone.
- **Yours.** The phone is the source of truth. The server holds an encrypted summary and an encrypted copy of your full workout history, so your assistant can find, fix and delete workouts. It can't read either without the secret in *your* connector URL, and every change goes back through the app, undoable for 30 days.

## Run your own (about 15 minutes)

You need: a Mac with **Xcode 26+**, **Node 22+**, a free **Cloudflare** account, and an iPhone on **iOS 26.1+**.

### 1. Server (Cloudflare Workers, free tier is plenty)

```sh
cd server
npm install
npx wrangler login
npx wrangler d1 create openweights     # paste the database_id into wrangler.jsonc
npx wrangler d1 migrations apply openweights --remote
npm run deploy                         # prints https://openweights.<you>.workers.dev
```

Before deploying, set `APPLE_APP_IDS` in `server/wrangler.jsonc` to your own
`<team id>.<bundle id>` (or remove it) so import links open your build of the app. The
server deletes accounts whose phone hasn't synced in 90 days; see
[server/README.md](server/README.md#data-retention).

### 2. App

```sh
brew install xcodegen
cd ios/OpenWeights
xcodegen generate
open OpenWeights.xcodeproj
```

In Xcode, select the **OpenWeights** target, then **Signing & Capabilities**, and pick
your team (a free Apple ID works; free provisioning expires after 7 days). Plug in your
iPhone and hit **Run**. During setup, paste your server URL from step 1 into **Server**.

### 3. Connect your assistant

In the app: **Today → Copy connector URL**.
In Claude: **Settings → Connectors → Add custom connector**, paste it, done.

Then try *"Plan tomorrow's workout and save it to OpenWeights."* Open the app and it's there.

> The connector URL contains your secret. Anyone with it can read your summary and send
> you plans, so treat it like a password. Settings → *Delete my data from the server*
> wipes everything server-side.

## What's in here

| Path | What |
|---|---|
| [`ios/`](ios/README.md) | SwiftUI app + `OpenWeightsKit` (database, sync, snapshot builder, load math) |
| [`server/`](server/README.md) | Cloudflare Worker: MCP tools, validation, encrypted storage |
| [`catalog/`](catalog/README.md) | 906 exercises, equipment vocabulary, gym presets |
| [`docs/`](docs/) | The [snapshot](docs/snapshot-schema.md) and [plan](docs/plan-schema.md) formats |

## Hacking on it

```sh
cd server && npm test                         # 88 tests
cd ios/OpenWeightsKit && swift test           # 32 tests, about 1 s on a Mac
cd server && npm run dev                      # local server on :8787 (the app's default)
```

## Status

Early but working end to end: chat → plan → phone → logged workout → the assistant sees it.
What's next: [docs/roadmap.md](docs/roadmap.md).

## License

Split by directory, details in [`LICENSE`](LICENSE):

- **Server:** [AGPL-3.0](server/LICENSE). Run a modified version as a service, and you share the changes.
- **iOS app and OpenWeightsKit:** [MPL-2.0](ios/LICENSE). Keep changes to our files open; ship it anywhere, App Store included.
- **Exercise catalog:** public domain ([Unlicense upstream, CC0 for our additions](catalog/LICENSE)). Take it.
