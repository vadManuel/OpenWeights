# App icon

**Open plate:** a weight plate with one 42° slice cut through the rim and the inner lip.
It stands for "open weights". Volt `#C8F25A` on graphite, matching the app.

| File | Use |
|---|---|
| `AppIcon.svg` | Default icon: graphite tile shaded `#1C1F24` → `#121418` |
| `AppIcon-Dark.svg` | iOS dark appearance |
| `AppIcon-Tinted.svg` | iOS tinted appearance: white rim and hub, `#BFBFBF` lip on black |

The PNGs in `ios/OpenWeights/Sources/Assets.xcassets/AppIcon.appiconset` are 1024 px renders
of these files (no alpha). To re-render on a Mac:
`qlmanage -t -s 1024 -o . AppIcon.svg`, then round-trip the result through JPEG with `sips` to drop the alpha channel.

For Liquid Glass on the home screen, import the layers into Icon Composer, back to front:
`icon-layer-0-background.svg`, `icon-layer-1-plate.svg` (rim and lip), `icon-layer-2-hub.svg`.

Kept clear of dumbbell and barbell glyphs, activity-style progress rings, speech bubbles,
and AI sparkles.
