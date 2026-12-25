#!/usr/bin/env python3
"""Generate rounded-corner app icons for Linux and Windows from the square master.

macOS/iOS apply their own rounded mask to a square source, so those platforms
keep the square `assets/icon/buddy_icon.png`. Linux and Windows render the raw
PNG/ICO as-is, so a bare square looks boxy next to the rounded macOS icon. This
script bakes an Apple-style rounded-rectangle mask (with alpha) into:

  * linux/runner/resources/app_icon.png        (window icon, loaded at runtime)
  * ~/.local/share/icons/hicolor/<sz>/apps/... (dev-install; only with
                                                --install-linux-theme)
  * windows/runner/resources/app_icon.ico       (taskbar / exe icon)
  * windows/packaging/msix/Assets/*.png         (the Microsoft Store package's
                                                logos, at their 100% sizes)

Usage:
  python3 tool/gen_rounded_icons.py [--install-linux-theme]
"""
import os
import sys

from PIL import Image, ImageDraw

MASTER = os.path.join("assets", "icon", "buddy_icon.png")
# Apple's icon corner radius is ~22.37% of the icon side (the "squircle" is very
# close to a rounded rect at this ratio at typical sizes).
RADIUS_RATIO = 0.2237
# Supersample factor for a crisp antialiased mask edge.
SS = 4
# The MSIX manifest's logos and their sizes at 100% scale, which the Windows App
# Certification Kit checks.
MSIX_LOGOS = {
    "StoreLogo.png": 50,
    "Square44x44Logo.png": 44,
    "Square150x150Logo.png": 150,
}


def rounded(im: Image.Image, size: int) -> Image.Image:
    """Return `im` resized to size×size with rounded-corner alpha applied."""
    base = im.convert("RGBA").resize((size, size), Image.LANCZOS)
    # Build a high-res mask then downsample → smooth (antialiased) corners.
    big = size * SS
    mask = Image.new("L", (big, big), 0)
    d = ImageDraw.Draw(mask)
    d.rounded_rectangle(
        (0, 0, big - 1, big - 1),
        radius=int(big * RADIUS_RATIO),
        fill=255,
    )
    mask = mask.resize((size, size), Image.LANCZOS)
    out = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    out.paste(base, (0, 0), mask)
    return out


def main() -> int:
    if not os.path.exists(MASTER):
        print(f"master not found: {MASTER}", file=sys.stderr)
        return 1
    master = Image.open(MASTER)

    # Linux window icon (loaded by the runner at startup).
    linux_out = os.path.join("linux", "runner", "resources", "app_icon.png")
    os.makedirs(os.path.dirname(linux_out), exist_ok=True)
    rounded(master, 512).save(linux_out)
    print(f"wrote {linux_out}")

    # Windows .ico (multi-size, as Explorer/taskbar pick per context).
    win_out = os.path.join("windows", "runner", "resources", "app_icon.ico")
    if os.path.isdir(os.path.dirname(win_out)):
        sizes = [16, 24, 32, 48, 64, 128, 256]
        rounded(master, 256).save(
            win_out, format="ICO", sizes=[(s, s) for s in sizes]
        )
        print(f"wrote {win_out} ({','.join(map(str, sizes))})")

    # The Microsoft Store package's logos (windows/packaging/msix/AppxManifest.xml):
    # an installed package shows these in Start and the taskbar, not the .ico.
    msix_dir = os.path.join("windows", "packaging", "msix", "Assets")
    if os.path.isdir(msix_dir):
        for name, size in MSIX_LOGOS.items():
            rounded(master, size).save(os.path.join(msix_dir, name))
        print(f"wrote {', '.join(MSIX_LOGOS)} in {msix_dir}")

    # Optional: refresh the dev machine's installed hicolor theme icons.
    if "--install-linux-theme" in sys.argv:
        base = os.path.expanduser("~/.local/share/icons/hicolor")
        for sz in (16, 24, 32, 48, 64, 128, 256, 512):
            d = f"{base}/{sz}x{sz}/apps"
            os.makedirs(d, exist_ok=True)
            rounded(master, sz).save(f"{d}/io.github.asingingbird.buddy.png")
        print(f"installed rounded hicolor icons under {base}")

    # Android LEGACY launcher icon (pre-Android-8, or launchers that ignore
    # adaptive icons) is a raw square mipmap. Round it to match. The ADAPTIVE
    # icon (mipmap-anydpi-v26/ic_launcher.xml) is intentionally left untouched:
    # the launcher masks those layers itself (circle/squircle/rounded-square per
    # device), so baking rounding in would double-mask/clip the corners.
    android_res = os.path.join("android", "app", "src", "main", "res")
    legacy = {
        "mipmap-mdpi": 48,
        "mipmap-hdpi": 72,
        "mipmap-xhdpi": 96,
        "mipmap-xxhdpi": 144,
        "mipmap-xxxhdpi": 192,
    }
    wrote_android = False
    for folder, sz in legacy.items():
        path = os.path.join(android_res, folder, "ic_launcher.png")
        if os.path.exists(path):
            rounded(master, sz).save(path)
            wrote_android = True
    if wrote_android:
        print(f"rounded Android legacy ic_launcher.png in {android_res}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
