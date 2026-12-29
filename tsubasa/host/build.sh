#!/bin/zsh
# Builds libtsubasa_mac.dylib (Tsubasa's native UI: the .mm files here plus
# libtsubasa_core.a) and the standalone test host, into
# $CARGO_TARGET_DIR/host/ (chromium/env.sh). Helium loads the dylib with
# --tsubasa-ui=<path>; the test host dlopens it the same way.
#
#   tsubasa/host/build.sh [--release]
set -e
here=${0:A:h}
source $here/../../chromium/env.sh
target=$CARGO_TARGET_DIR
profile=debug
cargo_flags=()
opt=-O1
if [[ $1 == --release ]]; then profile=release; cargo_flags=(--release); opt=-O2; fi
out=$target/host
mkdir -p $out
# The bundled SQLite in tsubasa-core builds for the same macOS as the rest.
export MACOSX_DEPLOYMENT_TARGET=14.0
(cd $here/.. && cargo build -q -p tsubasa-core $cargo_flags)
common=(-std=c++20 -fobjc-arc $opt -g -Wall -Wno-unguarded-availability-new -mmacosx-version-min=14.0
  -I $here -I $here/../crates/tsubasa-core/include)
# Apple Intelligence names for downloads (tsubasa_namer.swift): FoundationModels is weak, so the
# dylib still loads on macOS 14–25 (the namer then says it isn't available).
sdk=$(xcrun --show-sdk-path)
toolchain=$(dirname $(dirname $(xcrun --find swiftc)))
xcrun swiftc -c -parse-as-library -O -target arm64-apple-macos14.0 -module-name TsubasaNamer \
  $here/tsubasa_namer.swift -o $out/tsubasa_namer.o
# Page translation (tsubasa_translate.swift): Translation is weak too (macOS 26+).
xcrun swiftc -c -parse-as-library -O -target arm64-apple-macos14.0 -module-name TsubasaTranslate \
  $here/tsubasa_translate.swift -o $out/tsubasa_translate.o
# App icons (tsubasa_appicon.mm): each colourway in tsubasa/branding/icons (a 1024 PNG, made by
# branding/globe-icon/icons.py), linked in as a section of its own.
icons=()
for png in $here/../branding/icons/*.png; do
  icons+=(-Wl,-sectcreate,__TSUBASA,__icon_${png:t:r},$png)
done
# Built-in wallpapers (a space's image "tsubasa:<name>"): branding/wallpapers/<name>.jpg.
for jpg in $here/../branding/wallpapers/*.jpg; do
  icons+=(-Wl,-sectcreate,__TSUBASA,__wall_${jpg:t:r},$jpg)
done
# Reader's library (tsubasa_reader.mm), a section too.
icons+=(-Wl,-sectcreate,__TSUBASA,__reader,$here/reader/defuddle.full.js)
icons+=(-Wl,-sectcreate,__TSUBASA,__cuttings,$here/cuttings/cuttings.js)
# What Memory runs in pages (tsubasa_memory.mm).
icons+=(-Wl,-sectcreate,__TSUBASA,__memory,$here/memory/memory.js)
# What finds a page's files (tsubasa_downloads.mm).
icons+=(-Wl,-sectcreate,__TSUBASA,__downloads,$here/downloads/page-files.js)
# The tour's sky (tsubasa_tour_sky.mm), compiled when a tour begins.
icons+=(-Wl,-sectcreate,__TSUBASA,__tour_sky,$here/tour/sky.metal)
swift_link=(-L $sdk/usr/lib/swift -L $toolchain/lib/swift/macosx -Wl,-rpath,/usr/lib/swift -weak_framework FoundationModels -weak_framework Translation -framework NaturalLanguage)
clang++ $common -dynamiclib -install_name @rpath/libtsubasa_mac.dylib \
  $here/tsubasa_style.mm $here/tsubasa_strip.mm $here/tsubasa_bar.mm $here/tsubasa_panel.mm $here/tsubasa_overlays.mm $here/tsubasa_shield.mm $here/tsubasa_updates.mm $here/tsubasa_crashes.mm $here/tsubasa_translate.mm $here/tsubasa_fit.mm $here/tsubasa_reader.mm $here/tsubasa_memory.mm $here/tsubasa_rewind.mm $here/tsubasa_cuttings.mm $here/tsubasa_sitecard.mm $here/tsubasa_passwords.mm $here/tsubasa_agent.mm $here/tsubasa_agent_setup.mm $here/tsubasa_agent_chat.mm $here/tsubasa_watches.mm $here/tsubasa_boosts.mm $here/tsubasa_aboutyou.mm $here/tsubasa_localhost.mm $here/tsubasa_anywhere.mm $here/tsubasa_flights.mm $here/tsubasa_sky.mm $here/tsubasa_tour_sky.mm $here/tsubasa_tour_art.mm $here/tsubasa_tour.mm $here/tsubasa_downloads.mm $here/tsubasa_downloads_view.mm \
  $here/tsubasa_settings.mm $here/tsubasa_titles.mm $here/tsubasa_appicon.mm $here/tsubasa_menus.mm $here/tsubasa_theme.mm $here/tsubasa_files.mm $here/tsubasa_applesignin.mm $here/tsubasa_window.mm \
  $target/$profile/libtsubasa_core.a \
  -framework AppKit -framework QuartzCore -framework Metal -framework CoreText -framework CoreFoundation -framework Security -framework Carbon \
  -framework UniformTypeIdentifiers -framework Network -framework UserNotifications -framework Symbols -framework IOSurface -framework ImageIO -framework QuickLookThumbnailing -framework CoreServices -liconv \
  $out/tsubasa_namer.o $out/tsubasa_translate.o $swift_link $icons \
  -o $out/libtsubasa_mac.dylib
clang++ $common -framework AppKit -framework QuartzCore $here/test_host.mm $here/tsubasa_offscreen.mm -o $out/test_host
echo $out/libtsubasa_mac.dylib
