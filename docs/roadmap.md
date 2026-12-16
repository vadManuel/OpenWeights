# Roadmap

Where things stand and what's next. Update this as items land.

## Done

- Design: [snapshot](snapshot-schema.md) and [plan](plan-schema.md) formats, gyms, model-agnostic tools
- Exercise catalog (906 exercises), equipment vocabulary with aliases, gym presets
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
- Progress tab: workouts per week and streak; estimated 1-rep max per lift (best of the last
  3 workouts, restarting after 3+ weeks off), lift detail with every workout's best set,
  bests and recent sessions; work sets per muscle (last 7 days vs the 4 before), with
  VoiceOver chart descriptions
- Swap an exercise mid-workout (list ••• and guided •••): the plan's alternates, then similar
  moves the gym can do, or search; done sets stay with the old exercise, loads re-suggested
  from history, supersets keep their rounds, Undo
- iCloud backup: the whole database to the user's private CloudKit database after each
  workout, after the assistant sends something and daily; keeps 7 plus the largest; restore
  offered on a new install and in Settings (backs up the phone first)
- Import links open the app (Universal Links: the server serves apple-app-site-association
  from `APPLE_APP_IDS`)
- Four tabs: Today (just today), Plan (new from the assistant, the program, what it plans
  around, this week day by day; every open day starts from its preview), Progress (Trends |
  History in the top bar; Recently deleted at the end of History) and You (profile, gyms,
  injuries and limits, settings, your data). Old tab names in launch arguments still land
- Reps or hold, set by set: 178 catalog exercises (catalog/holds.json, reviewed by hand)
  can be logged as a timed hold with their load. The current set's caption switches it and
  can time it; guided mode offers the switch only during get-ready; strength estimates use
  rep sets only, holds get a longest hold per load. New measure load_time (Dumbbell Grip
  Hold); also Knee-to-Wall Ankle Rock and Dumbbell Standing March (909 exercises)
- Parity with the design canvas: You as drill-in screens, gym picker beside Up next's label
  (Manage gyms…), Plan marks new items and opens Injuries and limits, History search and
  Open in the hold menu, consistency target and weeks in a row, lock-screen elapsed time
- The assistant can manage everything: read, edit, delete and restore workouts; profile,
  goals, injuries, notes and body metrics. Climbing is a cardio type
- Server deletes accounts not synced in 90 days (daily cron, `last_seen_at`)
- Two live passes with Claude (results in [server/README.md](../server/README.md#evals-deferred))
- Licenses (AGPL server, MPL app, CC0 catalog), README with self-hosting guide

- Calories (#12): optional sex, birth year, height and weight (onboarding step and You ›
  Body), plus tape measurements (neck, waist; hips for women) for a US Navy body-fat
  estimate, and skinfold calipers (Jackson-Pollock 3-site; wins over the tape on the same
  day). Active calories per workout (Katch-McArdle or Mifflin-St Jeor resting rate,
  METs; ACSM speed and incline for walks, runs, hikes); none without the four details.
  Snapshot: `active_kcal` per recent session and the measurements; `log_body_metrics` takes
  them too
- Widgets (#14): next workout, this week and streak, home and lock screen (needs the App Group)
- Treadmill incline on cardio and plan segments; no manual heart rate; guided cardio shows
  intervals only for 2+; Undo after Next interval
- Redesign (simple black and white, Liquid Glass controls, violet accent, equipment drawings),
  every kind of set (supersets, holds, intervals, weighted and assisted bodyweight,
  plate-loaded, cables with saved setup, trap/EZ/Smith bars), Plan tab with program weeks,
  widgets (Training, Next up, Lock Screen), one Set done per set
- Calmer Today: the session's name, length and Start; the lifts, loads and the assistant's
  note are one tap away (See the lifts)
- Progress: each muscle group opens to its muscles and the lifts that counted; a lift's
  workout can be left out (a typo, an off day): not used for its trend, bests, suggested
  loads or the assistant's summary, still in History and muscle sets; put back any time
- Rest alerts asked for during onboarding (Not now: the app doesn't ask again; You › Rest
  alerts turns them on)
- Undo for gym changes the assistant makes: the toast after a sync says what changed, and
  the gym's screen keeps the latest change with Undo and Redo until you edit the gym
- Words of encouragement (#20): every workout from the assistant carries its own line,
  never a repeat of a recent one (the server checks against the snapshot's
  `recent_encouragement` and plans waiting to sync); the app plays it as the workout starts,
  word by word, before the first set
- Short titles (#19): session names ≤ 24 characters, program names ≤ 32; Start buttons say
  "Start workout" when a name doesn't fit
- Score and awards (Progress): one score that starts at 1,000 and follows estimated 1-rep maxes
  and run/row pace, with plate-colour ranks and its history over time; 96 awards in 24 families,
  each its own artwork, worked out from the whole history and shown once after Save; the
  assistant sees the score and recent awards (snapshot long_term)
- Apple Health (#13): workouts and body data read in, workouts saved out
- Gym editor: drawn areas, every machine named with its own numbers (unit, even or uneven
  stack, add-ons, plates and sled, cable stacks); a second machine of a kind with its own
  name and numbers, picked per exercise from the set screen; kettlebells marked in kg or lb;
  a stack's unit guessed from round numbers in the history; sets on a stack marked in the
  other unit show and take its own numbers
- Plate tree: a plate comes off after 12 weeks under its number; earned again, it slams back
  on in the celebration
- One cyan accent (done, today, links, main actions; the App color picker and its icons are gone)
- Guided: the last lift gets its reps-left question on a "Plan done" screen before Finish
- Program weeks run Monday to Sunday; double progression; cardio that grows (week
  cardio_scale, or progression auto with a ceiling)
- Move a planned workout to another day (the preview's calendar button), with Undo

## Next (agreed, not started)

1. **Sign the app with an explicit App ID** (Xcode → Settings → Accounts, then a Release
   build with the default entitlements): iCloud backup and Universal Links are built but need
   the iCloud and Associated Domains capabilities, which a wildcard profile can't carry.
   Until then builds use `CODE_SIGN_ENTITLEMENTS=Basic.entitlements OPENWEIGHTS_CLOUD_BACKUP=NO`.
2. **CloudKit production schema:** before TestFlight, deploy the `Backup` and `BackupIndex`
   record types from the development environment (CloudKit Console).
3. Restoring gyms, plans and settings from a JSON export (iCloud backup restores everything;
   a JSON export's workouts come back through the assistant).

## Later

- Layered app icon in Icon Composer (layers in docs/brand) so the home screen icon gets glass
- Guided intervals for distance-only segments (needs live distance, e.g. from a watch)
- Measurement reminders: once tape measurements and the body details are in, a reminder
  every two weeks to update them (tape, calipers, weight), from You › Body
- Pace/zone guidance during cardio; Apple Watch app
- Closer body fat (owner, Dec 16; not started): tape (US Navy) and calipers (JP3) are each
  about ±3–4 points and miss in different directions (an 18% tape beside a 14% caliper day
  is normal). In order of value: (1) log a scan (DEXA, Bod Pod, hydrostatic) as its own body
  fat entry; it calibrates each method's offset for this person (re-scan every 6–12 months)
  and corrects later tape and caliper estimates; (2) when tape and calipers fall in the same
  week, one combined estimate weighted by each method's error (calipers a little more), the
  separate readings under it; (3) optional 7-site calipers; (4) smart-scale (BIA) body fat
  from Apple Health weighted low and smoothed over 1–2 weeks. Trends over weeks, same method
  and conditions (morning, before eating or training), matter more than the absolute number.
- Live updates while the app is open (owner, Dec 16; on hold): the phone keeps a WebSocket to
  its account's Durable Object (the LiveClock class, already one per account, hibernating)
  only while in the foreground; when the assistant queues a change, the server sends "new
  items" and the phone syncs, so it shows in about a second. The existing sync moments stay
  (launch, foreground, pull to refresh, Sync now, after local changes, after Health reads).
  Needs a solid reconnect (every deploy drops connections; iOS closes it in the background;
  gym Wi-Fi). Cost: one request per app open and per assistant change; idle connections and
  server-to-phone messages are free. Rejected for now: APNs while open (tokens, an "open"
  flag, Apple in the middle) and 30-second polling (up to 30 s late).
- Heart rate drives growing cardio (owner, Dec 16): "Easy / About right / Hard" after a
  cardio block that grows on its own is for workouts without heart rate. Once heart rate
  comes in (Apple Watch, or Apple Health during the block), the question isn't shown:
  time in the planned zone decides instead (stayed in or under it: grow; drifted above:
  same; well above twice in a row: back off). Not built yet.
- Check the program screens on a device (built and tested, not yet looked at in use)
- Share from the celebration's shelf: an image of the workout's rank bar, bests and awards,
  sent or posted through the share sheet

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
