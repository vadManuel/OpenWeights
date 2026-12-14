"""Builds AppIcon.icon, AppIconPink.icon and AppIconCyan.icon (Icon Composer documents) from
the barbell-end drawing in docs/brand: background as the icon's fill, then the bar and collars,
then the plates in front, each layer in glass. Dark appearance swaps the layer images.
Run from the repo root: python3 docs/brand/make_icons.py ios/OpenWeights/Icons
Check a render: ictool (inside Icon Composer.app/Contents/Executables) with --export-image."""
import json, os, shutil, sys

out_dir = sys.argv[1] if len(sys.argv) > 1 else "ios/OpenWeights/Icons"
# Bar and collars, then plates (docs/brand/AppIcon.svg).
BAR = [(-40, 478, 320, 68, 34), (280, 402, 48, 220, 14), (674, 422, 44, 180, 12), (730, 460, 150, 104, 22)]
PLATES = [(340, 192, 104, 640, 28), (458, 192, 104, 640, 28), (576, 277, 84, 470, 26)]

def svg(rects, fill, stroke):
    body = "".join(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}" fill="{fill}" stroke="{stroke}" stroke-width="10"/>' for x, y, w, h, r in rects)
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">{body}</svg>'

def srgb(hexcolor):
    h = hexcolor.lstrip("#")
    r, g, b = (int(h[i:i + 2], 16) / 255 for i in (0, 2, 4))
    return f"srgb:{r:.5f},{g:.5f},{b:.5f},1.00000"

ICONS = {
    # name: (plates light, plates light stroke, plates dark, plates dark stroke)
    "AppIcon": ("#17191C", "#000000", "#ECEEEA", "#9AA0A6"),
    "AppIconPink": ("#C42A82", "#6E1449", "#EC5AA8", "#0E0F10"),
    "AppIconCyan": ("#0E7793", "#063E4E", "#2EC7FF", "#0E0F10"),
}
for name, (pl, pls, pd, pds) in ICONS.items():
    root = os.path.join(out_dir, f"{name}.icon")
    shutil.rmtree(root, ignore_errors=True)
    os.makedirs(os.path.join(root, "Assets"))
    files = {
        "plates.svg": svg(PLATES, pl, pls), "plates-dark.svg": svg(PLATES, pd, pds),
        "bar.svg": svg(BAR, "#D3D6D9", "#3F4246"), "bar-dark.svg": svg(BAR, "#6B7178", "#0E0F10"),
    }
    for f, text in files.items():
        open(os.path.join(root, "Assets", f), "w").write(text)

    def layer(base):
        return {"name": base, "glass": True,
                "image-name-specializations": [{"value": f"{base}.svg"}, {"appearance": "dark", "value": f"{base}-dark.svg"}]}

    doc = {
        "fill-specializations": [
            {"value": {"solid": srgb("#F4F4F2")}},
            {"appearance": "dark", "value": {"solid": srgb("#1A1B1D")}},
        ],
        # Front to back: plates, then the bar they sit on.
        "groups": [
            {"name": "Plates", "layers": [layer("plates")], "shadow": {"kind": "neutral", "opacity": 0.5},
             "translucency": {"enabled": True, "value": 0.2}, "specular": True},
            {"name": "Bar", "layers": [layer("bar")], "shadow": {"kind": "neutral", "opacity": 0.4},
             "translucency": {"enabled": True, "value": 0.3}, "specular": True},
        ],
        "supported-platforms": {"squares": ["iOS"]},
    }
    open(os.path.join(root, "icon.json"), "w").write(json.dumps(doc, indent=2) + "\n")
    print(root)
