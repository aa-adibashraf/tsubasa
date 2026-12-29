# Tsubasa branding

Everything that makes the Helium build show up as Tsubasa, apart from the code patch
(`chromium/patches/tsubasa/branding.patch`: name, bundle ID, profile folder, keychain,
`tsubasa://`). How the three steps fit into a build: `chromium/README.md`.

| File | What |
|---|---|
| `icons/` | The app icon in eight colourways (sky, midnight, amethyst, rose, sunset, jade, graphite, noir): the globe with the white wing (翼, *tsubasa*) on a deep blue tile, as 1024 PNGs (`icons/<name>.png` the rounded icon, `icons/art/<name>.png` the artwork full bleed). `sky` is the app's own icon; `host/build.sh` links all eight into the UI library for Settings › General › Look › App icon. |
| `globe-icon/` | Where they come from: `source.jpg` (the icon as a picture) and `icons.py`, which cuts its tile out and makes the colourways (hue turns and desaturations of the picture): `python3 globe-icon/icons.py [names]`. The flamboyant wing before it (until 2026-12-08) was drawn by `wing/`. |
| `wing/` | The generator of the earlier flat wing icon (kept for reference). |
| `logo.svg` | The small monochrome mark (three feathers) for Chromium's vector icons and wordmarks. Still the placeholder: it doesn't follow the wing yet. |
| `icon.json` | The macOS 26 app icon's layout (Icon Composer): the blue fill, then `icons/art/sky.png` as one flat full-bleed layer (no glass, no shadow); macOS rounds it. |
| `make.py` | Builds everything in `out/`: app icon PNGs from `icons/art/sky.png`, product logos and wordmarks from `logo.svg` (Geist, SIL OFL), Chromium vector icons, and the macOS `AppIcon.icon`, `Assets.car` and `app.icns` (through Chromium's `tools/mac/icons/compile_car.py`, Xcode 26's actool). |
| `win.py` | Windows' icons (`out/win/`: the app, a web page, a PDF, the Start menu's tiles) from `icons/sky.png`, with Pillow. |
| `out/` | The generated files, kept in the repo so a build doesn't need Xcode's actool. |
| `resources.txt` | Where each file in `out/` goes in Chromium's `src` (the branding part of Helium's `helium_resources.txt`). |
| `apply.sh <src>` | Copies them in. Run after `he setup` or `he resources`, which put Helium's back. |
| `name_substitution.py` | Standalone (no Helium code, no grit import): Chrome/Chromium → Tsubasa in the text of `.grd`/`.grdp` messages and `.xtb` translations, in place; remaps `.xtb` ids to the new fingerprints and drops duplicates. Keeps `chrome://`, Chrome Web Store, Root Program, Remote Desktop, Chrome(ium) OS, "The Chromium Authors". `sub <src> --backup <tar.gz>`, `restore`, `check` (fingerprint self-test). |

To change the app icon: replace `globe-icon/source.jpg` (or the colourways in `icons.py`), run `globe-icon/icons.py`, then
`python3 make.py --chromium <src>` and `./apply.sh <src>`, and rebuild (the colourways in
Settings come with the next `host/build.sh`).

To change the small mark: edit `logo.svg` (a 512 box, `currentColor` paths made of `M … C … C … Z`
cubics, which `make.py` turns into Chromium's vector format), then
`python3 make.py --chromium <src>` and `./apply.sh <src>`, and rebuild.

Helium's page icons (settings, history, downloads and so on) are left as Helium made them: they
aren't Helium's logo.
