# OpenWeights for iOS

| Path | What |
|---|---|
| `OpenWeightsKit/` | Swift package with all the logic: GRDB database, snapshot builder, sync engine, crypto, catalog, plan models, load resolution, workout drafting. Tests run on the Mac with `swift test`. |
| `OpenWeights/` | The SwiftUI app: onboarding, Today (plans from the assistant), workout logging, history, gyms, settings. A thin layer over OpenWeightsKit. The Xcode project is generated from `project.yml`. |

## Build and test

```sh
brew install xcodegen
cd ios/OpenWeightsKit && swift test                 # unit tests, about 1 s
cd ios/OpenWeights && xcodegen generate             # creates OpenWeights.xcodeproj (gitignored)
xcodebuild -project OpenWeights.xcodeproj -scheme OpenWeights \
  -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath ../build build
```

The server URL that onboarding suggests comes from `OPENWEIGHTS_SERVER_URL` in `project.yml`
(default `http://localhost:8787`; run `npm run dev` in `server/`). Users can change it during
setup until the first successful sync. To run on a device, pick your team in Xcode (or set
`DEVELOPMENT_TEAM` in `project.yml`).

### Full loop against a real server

```sh
cd server && npm run dev
cd ios/OpenWeightsKit && OPENWEIGHTS_LIVE_SERVER=http://127.0.0.1:8787 swift test --filter LiveServerTests
```

The phone syncs. An MCP client saves a gym and a plan, the phone pulls them and logs
the workout, and the assistant then sees the plan as completed.

### Simulator shortcuts (debug only)

- `-OpenWeightsDemo YES`: onboard with a demo profile and nine weeks of history, sync, and
  print `OPENWEIGHTS_CONNECTOR_URL …` to the console.
- `-OpenWeightsStartFirstPlan YES`: open the first planned session.

```sh
xcrun simctl launch --console-pty booted app.openweights.ios -OpenWeightsDemo YES
```

## Rules

- **The database is the source of truth.** Loads are stored in kg and distances in
  meters; they're converted only for display and the snapshot.
- **Sync order is pull → apply → upload snapshot → ack** (see `server/README.md`).
- **Cross-language contracts are tested both ways:** crypto vectors (`Fixtures/ts-vector.json`,
  `server/test/fixtures/swift-vector.json`), import links (`Fixtures/import-vector.json`),
  and the built snapshot (`server/test/fixtures/swift-snapshot.json`). Regenerate them with
  the `OPENWEIGHTS_WRITE_*` variables and the `server/scripts/make-*.ts` scripts.
- **The catalog is mirrored into `OpenWeightsKit/Sources/OpenWeightsKit/CatalogData` by
  `catalog/scripts/build_catalog.py`.** A test fails if the copies drift.
