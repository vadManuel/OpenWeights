# Roadmap

Where things stand and what's next. Update this as items land.

## Done

- Design: [snapshot](snapshot-schema.md) and [plan](plan-schema.md) formats, gyms, model-agnostic tools
- Exercise catalog (881 exercises), equipment vocabulary with aliases, gym presets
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
- Two live passes with Claude (results in [server/README.md](../server/README.md#evals-deferred))
- Licenses (AGPL server, MPL app, CC0 catalog), README with self-hosting guide

## Next (agreed, not started)

1. **Backup:** iCloud (CloudKit private database, the user's own iCloud) plus JSON/CSV
   export. History lives only on the phone today.
2. **Import links open the app:** serve `/.well-known/apple-app-site-association` from the
   Worker and add the Associated Domains entitlement. Today import links open a web page.
3. **Expire abandoned accounts:** delete server data for accounts that haven't synced in
   about 90 days (reinstalling the app creates a new account).

## Later

- Apple Health: body weight, sleep, HRV, resting HR, VO₂max, Apple Watch workouts
  (snapshot fields already exist)
- Progress charts: e1RM trends, weekly volume per muscle
- Swap an exercise mid-workout
- Guided cardio intervals: plans carry segments, but the draft keeps only their text;
  store them as data and step through each interval (push = Go, ease off = Rest)
- Guided cues while the phone is locked rely on notifications; background audio (cues
  and voice with the screen off) is a possible next step
- Session duration still counts paused time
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
