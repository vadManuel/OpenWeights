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

The app's icons are Icon Composer documents in `ios/OpenWeights/Icons` (`AppIcon.icon`,
`AppIconPink.icon`, `AppIconCyan.icon`), so the home screen draws them in Liquid Glass: the
background is the icon's fill, then two glass groups, the bar and collars behind and the plates
in front, with their own images for dark mode (the colors of `AppIcon-Dark.svg`). iOS makes the
tinted and clear looks from them. `make_icons.py` writes all three; open one in Icon Composer
to adjust the glass by hand. The SVGs above stay as the flat reference drawings.
