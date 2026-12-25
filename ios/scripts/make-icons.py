#!/usr/bin/env python3
"""Makes every app icon of Valerie, for the iPhone and the Mac, from the colors below and the drawings in ios/icons.

Each icon is made of layers that say what they become in each look. For Night, the usual icon, they go in the phone's app as a layered
Icon Composer file, ios/Valerie/AppIcon.icon, from which the system makes its default, dark, clear and tinted looks. The others are flat
pictures in ios/Valerie/Assets.xcassets/AppIcon-<name>.appiconset (default, dark, and tinted, which clear uses too), because Xcode adds
2 to 3 MB of pictures for older systems to every layered icon, and nothing turns that off. Apple's ictool makes the rest from layers:
  ios/Valerie/Assets.xcassets/Icon-<name>.imageset   the small pictures in the phone's list
  assets/Assets.car                                  the Mac's usual icon, which follows the Mac's icon style by itself
  assets/icons/<name>[-dark|-clear|-clear-dark].png  the other Mac icons, which src/app_icons.rs shows in the Mac's icon style (the
                                                     ones that differ only in color share V-clear.png and V-clear-dark.png)
The four for people who gave something are drawings as they are, and only on the phone: `make-icons.py supporters` makes just those.
Needs Xcode 26 or later and ImageMagick. A new icon also goes in IconView.swift and src/app_icons.rs.
"""
import json, pathlib, shutil, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
import xml.etree.ElementTree as ET

ROOT = pathlib.Path(__file__).resolve().parents[2]
PHONE, CATALOG = ROOT / "ios/Valerie", ROOT / "ios/Valerie/Assets.xcassets"
SVG = "http://www.w3.org/2000/svg"
ET.register_namespace("", SVG)
ICTOOL = pathlib.Path(subprocess.check_output(["xcode-select", "-p"], text=True).strip()).parent / "Applications/Icon Composer.app/Contents/Executables/ictool"

# The V in colors: background from and to, glow, the V from and to, the dot; first as usual, then on a dark Home Screen or Dock.
COLORS = {
    "Night": ("#232846 #3a2558 #9d8cff #ffffff #d9d3ff #ff7ab6", "#11132a #1c1130 #6f5fd0 #f4f1ff #b9aefc #ff7ab6"),
    "Paper": ("#faf7f2 #ece4f4 #c9bdf5 #3b2f6b #5a4a9c #ff5fa5", "#211c30 #14111d #5a4a9c #f5f0ff #cfc4f5 #ff5fa5"),
    "Ink": ("#050507 #17171c #4a4a55 #ffffff #c9c9d2 #ff7ab6", "#000000 #0b0b0e #33333c #ffffff #b4b4bf #ff7ab6"),
    "Coral": ("#ff6f8f #ff9a5a #ffd27a #ffffff #fff1e4 #5b2350", "#331420 #24110a #c4523f #ff9aa6 #ffb27a #ffd27a"),
    "Moss": ("#0f3b36 #1f5a3f #7fe0b0 #f4fff8 #c5f2d8 #ffd166", "#061e1b #0c2a1c #2f8f6a #d8f8e6 #8fe0b4 #ffd166"),
    "Sky": ("#4fb4ff #8f9dff #d3f4ff #ffffff #eaf4ff #ffe066", "#0b2138 #15193c #2f7fd0 #b5e1ff #82b4ff #ffe066"),
    "Butter": ("#ffe27a #ffc94d #fff6cf #4a2c12 #6d431c #ff5d5d", "#2e220b #1f1606 #80601a #ffe894 #ffc94d #ff5d5d"),
    "Grape": ("#5b1fb8 #a32bd6 #ff8df0 #ffffff #f6dcff #b8ff5c", "#1e0b3e #330f4b #9a35cc #f3cdff #cf8cff #b8ff5c"),
    "Cherry": ("#8f0f2e #c81e3f #ff7d6e #fff3ea #ffd3c9 #7be08a", "#2d0610 #400b18 #a8303a #ffb9b0 #ff7d7d #7be08a"),
    "Bubblegum": ("#ffb3d9 #ff8fc4 #fff0c9 #ffffff #fff0f8 #3ec6e0", "#301126 #3d102d #b04a80 #ffcbe5 #ff94c8 #3ec6e0"),
}
# An outline and not a stroked line: Apple's tools fill the space between the arms of an open line.
V = '<path d="M217.8 319.5A57.15 57.15 0 0 1 324.0 277.1L502.1 722.3C505.8 730.5 508.1 735.4 512.0 742.4C515.9 735.4 518.2 730.5 521.9 722.3L700.0 277.1A57.15 57.15 0 0 1 806.2 319.5L626.3 768.9C609.0 807.6 574.6 872.3 512.0 872.3C449.4 872.3 415.0 807.6 397.7 768.9Z" fill="#fff"/>'
DOT = '<circle cx="797.8" cy="765.5" r="67.1" fill="#fff"/>'


def glow(color):
    return (f'<defs><radialGradient id="g" cx="0.15" cy="0.95" r="0.8"><stop offset="0" stop-color="{color}" stop-opacity="0.55"/>'
            f'<stop offset="1" stop-color="{color}" stop-opacity="0"/></radialGradient></defs><rect width="1024" height="1024" fill="url(#g)"/>')


def srgb(color):
    return "srgb:" + ",".join(f"{int(color[i:i + 2], 16) / 255:.5f}" for i in (1, 3, 5)) + ",1.00000"


def fill(*colors, down=True):
    if len(colors) == 1:
        return {"solid": srgb(colors[0])}
    ends = {"start": {"x": 0.5, "y": 0}, "stop": {"x": 0.5, "y": 1}} if down else {"start": {"x": 0, "y": 0}, "stop": {"x": 1, "y": 1}}
    return {"linear-gradient": [srgb(c) for c in colors], "orientation": ends}


def looks(key, usual, dark=None, tinted=None):
    """A value that differs by look. "tinted" is what Apple's file calls the look in one color, clear ones too."""
    out = [{"value": usual}] if usual is not None else []
    out += [{"appearance": a, "value": v} for a, v in (("dark", dark), ("tinted", tinted)) if v is not None]
    return {key + "-specializations": out}


def layer(name, art, glass=True, **more):
    return {"name": name, "art": art, "glass": glass, **more}


def group(*layers, shadow=0.3):
    kind = {"kind": "neutral", "opacity": shadow} if shadow else {"kind": "none", "opacity": 0.5}
    return {"layers": list(layers), "shadow": kind, "translucency": {"enabled": False, "value": 0.5}}


def only(**opacity):
    """Shown in some looks: only(usual=1, dark=0, tinted=0)."""
    return looks("opacity", opacity["usual"], opacity["dark"], opacity["tinted"])


WHITE = fill("#ffffff")


def colored(usual, dark):
    (b1, b2, g, v1, v2, d), (db1, db2, dg, dv1, dv2, dd) = usual.split(), dark.split()
    return looks("fill", fill(b1, b2, down=False), fill(db1, db2, down=False)), [
        group(layer("dot", DOT, **looks("fill", fill(d), fill(dd), WHITE), **looks("opacity", None, None, 0.7))),
        group(layer("v", V, **looks("fill", fill(v1, v2), fill(dv1, dv2), WHITE))),
        group(layer("glow", glow(g), False, **only(usual=1, dark=0, tinted=0)), layer("glow-dark", glow(dg), False, **only(usual=0, dark=1, tinted=0)), shadow=0),
    ]


def parts(name):
    """The drawing's top-level shapes in order, each with the drawing's own definitions."""
    root = ET.parse(ROOT / f"ios/icons/{name}.svg").getroot()
    defs = "".join(ET.tostring(c, "unicode") for c in root if c.tag == f"{{{SVG}}}defs")
    return [defs + ET.tostring(c, "unicode") for c in root if c.tag != f"{{{SVG}}}defs"]


def dim(value):
    return looks("opacity", None, None, value)


def compass():
    _, dial, ticks, white, red, dot = parts("Compass")
    return looks("fill", fill("#ffffff", "#dfe3ea"), fill("#2c2f38", "#111217")), [
        group(layer("dot", dot, **dim(0.7))),
        group(layer("needle-white", white), layer("needle-red", red, **looks("fill", None, None, WHITE), **dim(0.6))),
        group(layer("ticks", ticks, False, **dim(0.7)), layer("dial", dial, False, **looks("fill", None, fill("#1b9fe0", "#1140b8")), **dim(0.3)), shadow=0),
    ]


def wheel():
    def slice_(path, a, b):
        return (f'<defs><linearGradient id="f" gradientUnits="userSpaceOnUse" x1="0" y1="76" x2="0" y2="948"><stop offset="0" stop-color="{a}"/>'
                f'<stop offset="1" stop-color="{b}"/></linearGradient></defs><path d="{path}" fill="url(#f)"/>')
    _, _, v, ball = parts("Wheel")
    return looks("fill", fill("#ffffff", "#e4e8ee"), fill("#2c2f38", "#111217")), [
        group(layer("ball", ball, **dim(0.7))),
        group(layer("v", v)),
        group(layer("red", slice_("M207.6 200A436 436 0 0 1 816.4 200L512 838Z", "#f7564a", "#d92b25"), False, **dim(0.35)),
              layer("green", slice_("M207.6 200A436 436 0 0 0 512 948V838Z", "#34bd5c", "#128040"), False, **dim(0.35)),
              layer("yellow", slice_("M816.4 200A436 436 0 0 1 512 948V838Z", "#ffdb4d", "#fbb00a"), False, **dim(0.35)), shadow=0),
    ]


def swoop():
    _, band, right, left, both, dot = parts("Swoop")
    return looks("fill", fill("#ffe3dc", "#d9d2ff", down=False), fill("#2a1726", "#171433", down=False)), [
        group(layer("dot", dot, **looks("fill", None, fill("#9d8cff"), WHITE), **dim(0.7))),
        group(layer("both", both, False, **looks("fill", None, fill("#b04be0")), **dim(0)), layer("left", left, False, **looks("fill", None, fill("#7f73ff", "#4d3ff5"), WHITE)),
              layer("right", right, False, **looks("fill", None, None, WHITE), **dim(0.75))),
        group(layer("band", band, False, **looks("opacity", 1, 0.55, 0.3)), shadow=0),
    ]


def space():
    _, nebula, stars, v, rocket, planet = parts("Space")
    return looks("fill", fill("#120f3a", "#3a2278"), fill("#05040f", "#191038")), [
        group(layer("rocket", rocket, False), layer("planet", planet, False, **dim(0.75))),
        group(layer("v", v, False, **looks("fill", None, None, WHITE), **dim(0.85))),
        group(layer("stars", stars, False), layer("nebula", nebula, False, **looks("opacity", 1, 0.7, 0)), shadow=0),
    ]


def pixel():
    rects = list(ET.parse(ROOT / "ios/icons/Pixel.svg").getroot()[0])
    pick = lambda f: '<g shape-rendering="crispEdges">' + "".join(ET.tostring(r, "unicode") for r in rects if f(r.get("fill"))) + "</g>"
    v, shade, dot = "#f4ffe8", "#1d7a5f", "#ff5fa5"
    bands = pick(lambda f: f not in (v, shade, dot))
    return looks("fill", fill("#8ff0a4", "#239775"), fill("#0f3d30", "#06201a")), [
        group(layer("dot", pick(lambda f: f == dot), False, **looks("fill", None, None, WHITE), **dim(0.7)), layer("v", pick(lambda f: f == v), False), shadow=0),
        group(layer("shade", pick(lambda f: f == shade), False, **looks("opacity", 1, 0.8, 0)), layer("bands", bands, False, **looks("opacity", 1, 0.16, 0)), shadow=0),
    ]


def groovy():
    _, stripes, dot = parts("Groovy")
    g = ET.fromstring(stripes)
    each = []
    for i, p in enumerate(list(g)):
        one = ET.Element(g.tag, g.attrib)
        one.append(p)
        each.append(layer(f"stripe-{i + 1}", ET.tostring(one, "unicode"), False, **dim((0.2, 0.35, 0.5, 0.7, 1)[i]), **looks("fill", None, None, WHITE)))
    return looks("fill", fill("#4a1f33"), fill("#260f1b", "#160810")), [group(layer("dot", dot, **dim(0.7))), group(*reversed(each), shadow=0.2)]


SUPPORTERS = {"Heart": 60, "Gold": 100, "Aurora": 85, "Neon": 100}
SMALL = '{\n  "images" : [ { "filename" : "icon.png", "idiom" : "universal" } ],\n  "info" : { "author" : "xcode", "version" : 1 }\n}\n'
ICONS = {n: colored(*c) for n, c in COLORS.items()} | {"Compass": compass(), "Wheel": wheel(), "Swoop": swoop(), "Space": space(), "Pixel": pixel(), "Groovy": groovy()}


def value(item, key, look, default):
    """What a layer or background says for a look: its own value, else the usual one."""
    said = {s.get("appearance"): s["value"] for s in item.get(key + "-specializations", [])}
    return said.get(look, said.get(None, default))


def flat(name, background, groups, look, to, work):
    """The layers as one picture without glass, filling the square (iOS rounds the corners itself)."""
    def svg(body, png):
        png.with_suffix(".svg").write_text(f'<svg xmlns="{SVG}" width="1024" height="1024" viewBox="0 0 1024 1024">{body}</svg>')
        run("sips", "-s", "format", "png", png.with_suffix(".svg"), "--out", png)

    def filled(fill, png, box=(0, 0, 1024, 1024)):
        x, y, w, h = box
        hexes = ["#" + "".join(f"{round(float(c) * 255):02x}" for c in s[5:].split(",")[:3]) for s in fill.get("linear-gradient", [fill.get("solid")])]
        ends = fill.get("orientation", {"start": {"x": 0, "y": 0}, "stop": {"x": 0, "y": 1}})
        at = " ".join(f'{k}="{o + s * ends[e][a]}"' for k, e, a, o, s in (("x1", "start", "x", x, w), ("y1", "start", "y", y, h), ("x2", "stop", "x", x, w), ("y2", "stop", "y", y, h)))
        svg(f'<defs><linearGradient id="f" gradientUnits="userSpaceOnUse" {at}><stop offset="0" stop-color="{hexes[0]}"/><stop offset="1" stop-color="{hexes[-1]}"/>'
            f'</linearGradient></defs><rect width="1024" height="1024" fill="url(#f)"/>', png)

    base = work / f"{name}-{look}"
    under = base.with_name(base.name + "-0.png")
    filled({"solid": srgb("#000000")} if look == "tinted" else value(background, "fill", look, None), under)
    stack = [under]
    for n, part in enumerate((p for g in reversed(groups) for p in reversed(g["layers"])), 1):
        shown, fill = value(part, "opacity", look, 1), value(part, "fill", look, None)
        if not shown:
            continue
        art = base.with_name(f"{base.name}-{n}.png")
        svg(part["art"], art)
        paint = []
        if fill:
            size, x, y = subprocess.check_output(["magick", art, "-format", "%@", "info:"], text=True).split("+")
            color = art.with_name(art.stem + "-fill.png")
            filled(fill, color, (int(x), int(y), *map(int, size.split("x"))))
            paint = [color, "+swap", "-compose", "DstIn", "-composite"]
        stack += ["(", art, *paint, "-channel", "A", "-evaluate", "multiply", shown, "+channel", ")", "-compose", "Over", "-composite"]
    run("magick", *stack, *(["-colorspace", "Gray"] if look == "tinted" else []), "-alpha", "off", "-depth", "8", "-strip", to)


def icon_set(name, background, groups, work):
    out = CATALOG / f"AppIcon-{name}.appiconset"
    out.mkdir(exist_ok=True)
    images = []
    for look, file in ((None, "icon.png"), ("dark", "dark.png"), ("tinted", "tinted.png")):
        flat(name, background, groups, look, out / file, work)
        kind = {"appearances": [{"appearance": "luminosity", "value": look}]} if look else {}
        images.append({**kind, "filename": file, "idiom": "universal", "platform": "ios", "size": "1024x1024"})
    (out / "Contents.json").write_text(json.dumps({"images": images, "info": {"author": "xcode", "version": 1}}, indent=2) + "\n")


def supporter(name, work):
    """A flat drawing, with the bare V for tinted Home Screens. How bright it is on a dark one comes from SUPPORTERS."""
    out, small = CATALOG / f"AppIcon-{name}.appiconset", CATALOG / f"Icon-{name}.imageset"
    out.mkdir(exist_ok=True)
    small.mkdir(exist_ok=True)
    plain = work / f"{name}.svg"
    plain.write_text(f'<svg xmlns="{SVG}" width="1024" height="1024" viewBox="0 0 1024 1024"><rect width="1024" height="1024"/>{V}<g opacity="0.7">{DOT}</g></svg>')
    images = []
    for look, file, art, more in ((None, "icon.png", ROOT / f"ios/icons/{name}.svg", []),
                                  ("dark", "dark.png", ROOT / f"ios/icons/{name}.svg", ["-modulate", SUPPORTERS[name]]),
                                  ("tinted", "tinted.png", plain, ["-colorspace", "Gray"])):
        png = work / f"{name}-{file}"
        run("sips", "-s", "format", "png", art, "--out", png)
        run("magick", png, *more, "-alpha", "off", "-depth", "8", "-strip", out / file)
        kind = {"appearances": [{"appearance": "luminosity", "value": look}]} if look else {}
        images.append({**kind, "filename": file, "idiom": "universal", "platform": "ios", "size": "1024x1024"})
    (out / "Contents.json").write_text(json.dumps({"images": images, "info": {"author": "xcode", "version": 1}}, indent=2) + "\n")
    run("magick", out / "icon.png", "-resize", "192x192", "-strip", small / "icon.png")
    (small / "Contents.json").write_text(SMALL)


def write(name, background, groups, folder):
    out = folder / f"AppIcon{'' if name == 'Night' else '-' + name}.icon"
    shutil.rmtree(out, ignore_errors=True)
    (out / "Assets").mkdir(parents=True)
    for g in groups:
        for part in g["layers"]:
            part["image-name"] = part["name"] + ".svg"
            (out / "Assets" / part["image-name"]).write_text(f'<svg xmlns="{SVG}" width="1024" height="1024" viewBox="0 0 1024 1024">{part.pop("art")}</svg>\n')
    (out / "icon.json").write_text(json.dumps({**background, "groups": groups, "supported-platforms": {"squares": "shared"}}, indent=1) + "\n")
    return out


def run(*args):
    done = subprocess.run([str(a) for a in args], capture_output=True, text=True)
    if done.returncode or "actool.errors" in done.stdout:
        sys.exit(f"{args[0]} failed:\n{done.stdout}{done.stderr}")


def render(icon, to, look, size, platform="macOS"):
    run(ICTOOL, icon, "--export-image", "--output-file", to, "--platform", platform, "--rendition", look, "--width", size, "--height", size, "--scale", 1)


def mac_picture(icon, to, look, work):
    """On the Mac's grid: 824 of 1024 wide, with a shadow, at half that size. ictool draws in Display P3."""
    face = work / to.name
    render(icon, face, look, 412)
    gray = [] if look in ("Default", "Dark") else ["-colorspace", "Gray"]
    run("magick", "(", face, "-profile", "/System/Library/ColorSync/Profiles/sRGB Profile.icc", "-background", "none", "-gravity", "center", "-extent", "512x512", ")",
        "(", "+clone", "-fill", "#0b0a1a", "-colorize", "100", "-channel", "A", "-evaluate", "multiply", "0.4", "+channel", "-roll", "+0+7", "-channel", "RGBA", "-blur", "0x9", ")",
        "+swap", "-background", "none", "-composite", *gray, "-depth", "8", "-strip", f"PNG32:{to}")


def main():
    pictures = ROOT / "assets/icons"
    pictures.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        work = pathlib.Path(tmp)
        for name in SUPPORTERS:
            supporter(name, work)
        if sys.argv[1:] == ["supporters"]:
            return

        def make(name):
            background, groups = ICONS[name]
            if name != "Night":
                icon_set(name, background, groups, work)
            icon = write(name, background, groups, PHONE if name == "Night" else work)
            small = CATALOG / f"Icon-{name}.imageset"
            small.mkdir(exist_ok=True)
            render(icon, small / "icon.png", "Default", 192, "iOS")
            (small / "Contents.json").write_text(SMALL)
            for look, end in (("Default", ""), ("Dark", "-dark"), ("ClearLight", "-clear"), ("ClearDark", "-clear-dark")):
                base = "V" if name in COLORS and "clear" in end else name
                if name != "Night" and (base != "V" or name == "Paper"):
                    mac_picture(icon, pictures / f"{base}{end}.png", look, work)

        with ThreadPoolExecutor(4) as pool:
            list(pool.map(make, ICONS))
        run("xcrun", "actool", PHONE / "AppIcon.icon", "--compile", work, "--platform", "macosx", "--minimum-deployment-target", "14.0",
            "--app-icon", "AppIcon", "--output-partial-info-plist", work / "part.plist")
        shutil.copy(work / "Assets.car", ROOT / "assets/Assets.car")


if __name__ == "__main__":
    main()
