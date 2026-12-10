# Clout for iOS

| Path | What |
|---|---|
| `CloutKit/` | Swift package with all the logic: GRDB database, snapshot builder, sync engine, crypto, catalog, plan models, load resolution, workout drafting. Tests run on the Mac with `swift test`. |
| `Clout/` | The SwiftUI app: onboarding, Today (plans from the assistant), workout logging, history, gyms, settings. A thin layer over CloutKit. The Xcode project is generated from `project.yml`. |

## Build and test

```sh
brew install xcodegen
cd ios/CloutKit && swift test                       # unit tests, about 1 s
cd ios/Clout && xcodegen generate                   # creates Clout.xcodeproj (gitignored)
xcodebuild -project Clout.xcodeproj -scheme Clout \
  -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath ../build build
```

Debug builds talk to `http://localhost:8787` (`CLOUT_SERVER_URL` in `project.yml`).
Run the server with `npm run dev` in `server/`.

### Full loop against a real server

```sh
cd server && npm run dev
cd ios/CloutKit && CLOUT_LIVE_SERVER=http://127.0.0.1:8787 swift test --filter LiveServerTests
```

The phone syncs. An MCP client saves a gym and a plan, the phone pulls them and logs
the workout, and the assistant then sees the plan as completed.

### Simulator shortcuts (debug only)

- `-CloutDemo YES`: onboard with a demo profile and nine weeks of history, sync, and
  print `CLOUT_CONNECTOR_URL …` to the console.
- `-CloutStartFirstPlan YES`: open the first planned session.

```sh
xcrun simctl launch --console-pty booted app.clout.ios -CloutDemo YES
```

## Rules

- **The database is the source of truth.** Loads are stored in kg and distances in
  meters; they're converted only for display and the snapshot.
- **Sync order is pull → apply → upload snapshot → ack** (see `server/README.md`).
- **Cross-language contracts are tested both ways:** crypto vectors (`Fixtures/ts-vector.json`,
  `server/test/fixtures/swift-vector.json`), import links (`Fixtures/import-vector.json`),
  and the built snapshot (`server/test/fixtures/swift-snapshot.json`). Regenerate them with
  the `CLOUT_WRITE_*` variables and the `server/scripts/make-*.ts` scripts.
- **The catalog is mirrored into `CloutKit/Sources/CloutKit/CatalogData` by
  `catalog/scripts/build_catalog.py`.** A test fails if the copies drift.
