# App icon

**Barbell end:** a bar with three plates loaded and a collar, drawn like the plates in the
app. Black and white like the rest of the app (Dec 2026: violet dropped): ink plates on the
whiteboard in the default icon, chalk plates on rubber black in dark mode.

| File | Use |
|---|---|
| `AppIcon.svg` | Default icon: ink `#17191C` plates on `#F4F4F2`, steel bar and collars |
| `AppIcon-Dark.svg` | iOS dark appearance: chalk `#ECEEEA` plates on `#1A1B1D` |
| `AppIcon-Tinted.svg` | iOS tinted appearance: white plates, grey steel, on black |
| `AppIcon-Pink.svg`, `AppIcon-Pink-Dark.svg` | Alternate icon for App color › Pink: `#C42A82` plates (light), `#EC5AA8` (dark) |
| `AppIcon-Cyan.svg`, `AppIcon-Cyan-Dark.svg` | Alternate icon for App color › Cyan: `#0E7793` plates (light), `#2EC7FF` (dark) |

The PNGs in `ios/OpenWeights/Sources/Assets.xcassets/AppIcon.appiconset` are 1024 px renders
of these files with no alpha channel (render, then round-trip through JPEG with `sips`). The
alternate icons (`AppIconPink.appiconset`, `AppIconCyan.appiconset`) share the default tinted
PNG: tinting removes the color anyway.

For Liquid Glass on the home screen, import the layers into Icon Composer, back to front:
`icon-layer-0-background.svg`, `icon-layer-1-bar.svg` (bar and collars),
`icon-layer-2-plates.svg`.
