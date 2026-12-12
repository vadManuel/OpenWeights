# App icon

**Barbell end:** a bar with three plates loaded and a collar, drawn like the plates in the
app. Black and white like the rest of the app (Dec 2026: violet dropped). The default icon is
the dark one (owner, Dec 12): chalk plates on rubber black, in every appearance. iOS 26's
"Default" icon style never switches to the dark variant, so the default is dark itself.

| File | Use |
|---|---|
| `AppIcon.svg` | Default icon (same as dark): chalk `#ECEEEA` plates on `#1A1B1D` |
| `AppIcon-Light.svg` | The earlier light icon, not used: ink `#17191C` plates on `#F4F4F2` |
| `AppIcon-Dark.svg` | iOS dark appearance: chalk `#ECEEEA` plates on `#1A1B1D` |
| `AppIcon-Tinted.svg` | iOS tinted appearance: white plates, grey steel, on black |

The PNGs in `ios/OpenWeights/Sources/Assets.xcassets/AppIcon.appiconset` are 1024 px renders
of these files with no alpha channel (render, then round-trip through JPEG with `sips`).

For Liquid Glass on the home screen, import the layers into Icon Composer, back to front:
`icon-layer-0-background.svg`, `icon-layer-1-bar.svg` (bar and collars),
`icon-layer-2-plates.svg`.
