# Roadmap

Where things stand and what's next. Update this as items land.

## Done

- Design: [snapshot](snapshot-schema.md) and [plan](plan-schema.md) formats, gyms, model-agnostic tools
- Exercise catalog (900 exercises), equipment vocabulary with aliases, gym presets
- Server on Cloudflare Workers + D1: MCP tools (read, write, import links), validation,
  encryption at rest, abuse limits; deployed and passing the full live loop
- iOS app: onboarding (incl. server URL), Today (plans, programs), workout logging with
  suggested loads, rest timer, "last time", plate breakdown, supersets/circuits as rounds,
  cardio logging, history, gyms, settings; sync and import links
- Redesign ("Iron & Volt"): one Up next card with an inline gym picker, week strip, big
  mid-set targets (52 pt fields, 58 pt done tick), RPE on every set, collapsing finished
  exercises, rest ring, RPE chips on finish, 3-step onboarding, training days per gym,
  light and dark mode
- Guided mode: one step at a time (set → rest → next set, supersets by round, timed sets
  after a 10-second get-ready, hold to stop early), six cues plus optional voice and
  haptics (each switchable), "how many more could you have done?" after an exercise's last
  set, pause, skip, previous, Live Activity on the lock screen and Dynamic Island
- Guided cardio intervals (timed segments, push = Go, ease off = Rest, then log), cues and
  voice with the phone locked (background audio while guided with sound on), paused time
  left out of session duration (`session.paused_s`)
- Liquid Glass (iOS 26.1+): glass on the control layer only (guided header, list toolbar and
  rest bar, pause sheet, toast), capsule buttons, the running workout minimizes into the
  tab bar accessory, tab bar minimizes on scroll; content stays solid
- Optional warm-up and cool-down rounds from the plan (blocks with phase warmup/cooldown):
  run first/last, skip the whole round in one tap, left out of plan completion, warm-up
  sets logged as warm-ups. Circuits now repeat for their `rounds`. No round is added by
  the app on its own (`warmup: "auto"` is reserved)
- Import history through the assistant (`import_history`: Fitbod, Strong, Hevy or an
  OpenWeights export; batches of 30, re-imports skip what's there) and export everything
  from Settings (JSON with every table and an importable `history`, plus a CSV of sets).
  Custom exercises the assistant defines in plans are now saved on the phone too
- Two live passes with Claude (results in [server/README.md](../server/README.md#evals-deferred))
- Licenses (AGPL server, MPL app, CC0 catalog), README with self-hosting guide

## Next (agreed, not started)

1. **Backup:** iCloud (CloudKit private database, the user's own iCloud). JSON/CSV export
   is done; its workouts can be brought back through the assistant (`import_history`). Restoring gyms, plans and settings from an export is not built yet.
2. **Import links open the app:** serve `/.well-known/apple-app-site-association` from the
   Worker and add the Associated Domains entitlement. Today import links open a web page.
3. **Expire abandoned accounts:** delete server data for accounts that haven't synced in
   about 90 days (reinstalling the app creates a new account).

## Later

- Apple Health: body weight, sleep, HRV, resting HR, VO₂max, Apple Watch workouts
  (snapshot fields already exist)
- Progress charts: e1RM trends, weekly volume per muscle
- Swap an exercise mid-workout
- Layered app icon in Icon Composer (layers in docs/brand) so the home screen icon gets glass
- Guided intervals for distance-only segments (needs live distance, e.g. from a watch)
- Climbing as a cardio modality (today it's "other", which shows a meaningless distance field)
- Ask for notification permission during onboarding instead of at the first rest timer
- Onboarding: birth year, sex, height (optional; used for heart-rate zones and norms)
- Undo for gym changes made by the assistant
- Pace/zone guidance during cardio; Apple Watch app
- Check the program screens on a device (built and tested, not yet looked at in use)

## Before anyone else uses it

- Evals (see [server/README.md → Evals](../server/README.md#evals-deferred); the
  "full loop" trigger is met)
- TestFlight build
- CI: server tests and `swift test` on every push
- Re-check ChatGPT and Gemini support before claiming it

## Open product questions

- Recovery model scaling is a hand-tuned guess; tune it with real use.
- Fixed weights vs. RPE targets: plans with fixed loads never auto-progress. Consider
  switching to RPE targets once there's logged history.
