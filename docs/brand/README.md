# App icon

**Barbell end:** a bar with three plates loaded and a collar, drawn like the plates in the
app. The plates are in the app's accent: cyan by default, pink when You › Pink app color is on
(the icon always follows the switch; Dec 2026).

| File | Use |
|---|---|
| `AppIcon-Cyan.svg`, `AppIcon-Cyan-Dark.svg` | The main icon's colors: cyan plates (the Icon Composer document uses `#0890C0` light, `#2EC7FF` dark) |
| `AppIcon-Pink.svg`, `AppIcon-Pink-Dark.svg` | Alternate icon for Pink app color: hot pink `#D80A80` plates (light), `#FF2E9A` (dark) |
| `AppIcon.svg`, `AppIcon-Dark.svg`, `AppIcon-Tinted.svg` | Earlier black-and-white drawings (tinted: white plates, grey steel, on black) |

The app's icons are Icon Composer documents in `ios/OpenWeights/Icons` (`AppIcon.icon`, cyan,
and `AppIconPink.icon`), so the home screen draws them in Liquid Glass: the background is the
icon's fill, then two glass groups, the bar and collars behind and the plates in front, with
their own images for dark mode. iOS makes the tinted and clear looks from them. Open one in Icon
Composer to adjust the glass by hand. The SVGs above stay as the flat reference drawings.
