#!/bin/zsh
# Copyright 2026 The Tsubasa Authors
# Use of this source code is governed by a GPL-3.0 license.
#
# Tsubasa as an app to use: the release build (out/Release) with Tsubasa's UI inside it, signed,
# installed in /Applications. Launched from the Dock or Finder it starts as Tsubasa (the browser
# finds Contents/Frameworks/libtsubasa_mac.dylib and starts in Tsubasa's mode).
#
#   chromium/package.sh                  sign with your Apple Development identity, install
#   chromium/package.sh --identity "Developer ID Application: …"
#   chromium/package.sh --identity -     ad-hoc (no identity; macOS may ask for keychain access
#                                        again after each new build)
#   chromium/package.sh --no-install     only make dist/<time>/Tsubasa.app
#
# A UI change needs only this again (no browser rebuild). Signing follows ungoogled-chromium-macos's
# sign_and_package_app.sh: inside out, hardened runtime, Chromium's entitlements for the helpers.
#
# Passkeys and Apple's iCloud Passwords helper need Apple's web-browser entitlement
# (com.apple.developer.web-browser.public-key-credential), which only a Developer ID signature can
# carry, with its provisioning profile embedded: $TSUBASA_PROFILE, by default
# $TSUBASA_CHROMIUM/signing/Tsubasa_Developer_ID.provisionprofile (kept out of the repo). Other
# identities sign without it (macOS would refuse to launch the app with the profile's claim).
set -e
here=${0:A:h}
repo=${here:h}
source $here/env.sh
ug=${UG_ROOT:-$TSUBASA_CHROMIUM/ungoogled-macos}  # UG_ROOT: another tree (a new Chromium version)
built=$ug/build/src/out/Release/Tsubasa.app
entitlements=$ug/entitlements
identity=""
install=true
while (( $# )); do
  case $1 in
    --identity) identity=$2; shift 2 ;;
    --no-install) install=false; shift ;;
    *) echo "package.sh [--identity NAME|-] [--no-install]" >&2; exit 2 ;;
  esac
done
[[ -d $built ]] || { echo "no release build at $built (ug release)" >&2; exit 1; }
if [[ -z $identity ]]; then
  identity=$(security find-identity -v -p codesigning | sed -nE 's/.*"(Apple Development: [^"]+)".*/\1/p' | head -1)
  [[ -n $identity ]] || { echo "no Apple Development identity in the keychain: --identity NAME, or - for ad-hoc" >&2; exit 1; }
fi
echo "package: signing as ${identity}"

# The UI, built for release; and `tsubasa`, the command agents drive it with.
lib=$($repo/tsubasa/host/build.sh --release | tail -1)
(cd $repo/tsubasa && cargo build -q --release -p tsubasa-cli)
cli=$CARGO_TARGET_DIR/release/tsubasa

# A fresh copy (never the build itself).
stamp=$(date +%Y%m%d-%H%M%S)
dist=$TSUBASA_CHROMIUM/dist/$stamp
mkdir -p $dist
ditto $built $dist/Tsubasa.app
app=$dist/Tsubasa.app
framework="$app/Contents/Frameworks/Tsubasa Framework.framework"
helpers="$framework/Helpers"
cp $lib "$app/Contents/Frameworks/libtsubasa_mac.dylib"
mkdir -p "$app/Contents/Helpers"
cp $cli "$app/Contents/Helpers/tsubasa"
# Built-in extensions (chrome/browser/tsubasa/builtin_extensions.mm reads them from here): uBlock
# Origin (staged in $TSUBASA_WORK, see README) and the Web Store's fixups (this repo).
extdir=$TSUBASA_CHROMIUM/tsubasa-extensions
if [[ -f $extdir/ublock/manifest.json ]]; then
  mkdir -p "$app/Contents/Resources/tsubasa-extensions"
  ditto $extdir/ublock "$app/Contents/Resources/tsubasa-extensions/ublock"
  # uBlock turns the browser's preloading off by default, over Settings › General › Preload pages:
  # start with it left alone (its own setting still turns it off).
  ubg="$app/Contents/Resources/tsubasa-extensions/ublock/js/background.js"
  sed -i '' 's/prefetchingDisabled: true,/prefetchingDisabled: false,/' "$ubg"
  grep -q 'prefetchingDisabled: false,' "$ubg" || { echo "package: uBlock's prefetchingDisabled default moved: see package.sh" >&2; exit 1; }
  # One uBlock for private windows too. Split, they get a copy of their own, which is still starting
  # when the first private page loads: its ads come through.
  umf="$app/Contents/Resources/tsubasa-extensions/ublock/manifest.json"
  sed -i '' 's/"incognito": "split"/"incognito": "spanning"/' "$umf"
  grep -q '"incognito": "spanning"' "$umf" || { echo "package: uBlock's incognito mode moved: see package.sh" >&2; exit 1; }
else
  echo "package: no uBlock Origin at $extdir/ublock: the app ships without it" >&2
fi
mkdir -p "$app/Contents/Resources/tsubasa-extensions"
ditto $repo/chromium/extensions/webstore "$app/Contents/Resources/tsubasa-extensions/webstore"
ditto $repo/chromium/extensions/pip "$app/Contents/Resources/tsubasa-extensions/pip"
# Updates (Sparkle 2, vendored in $TSUBASA_WORK): the framework, the feed's address and public key, and
# a build number after Chromium's own version (Sparkle compares CFBundleVersion; Chromium finds its
# framework by the version compiled in, so the plist's can carry ours). The feed is the public
# repo's latest GitHub release (chromium/release.sh puts it there); TSUBASA_FEED moves it (the local
# feed of publish-update.sh: http://127.0.0.1:8790/appcast.xml).
plist="$app/Contents/Info.plist"
sparkle=$TSUBASA_CHROMIUM/vendor/Sparkle-2.10.1
feed=${TSUBASA_FEED:-https://github.com/${TSUBASA_RELEASE_REPO:-aa-adibashraf/tsubasa}/releases/latest/download/appcast.xml}
chromium_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${chromium_version}.$(date -u +%Y%m%d%H%M)" "$plist"
# Tsubasa's interface needs macOS 14 (Chromium itself says 13): Finder and Sparkle refuse it on 13.
/usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion 14.0" "$plist"
if [[ -d $sparkle/Sparkle.framework ]]; then
  ditto $sparkle/Sparkle.framework "$app/Contents/Frameworks/Sparkle.framework"
  # Its XPC services are for sandboxed apps; Tsubasa isn't one.
  rm -rf "$app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices" "$app/Contents/Frameworks/Sparkle.framework/XPCServices"
  for kv in "SUFeedURL string $feed" "SUPublicEDKey string $(cat $here/sparkle-public-key.txt)" \
            "SUEnableAutomaticChecks bool true" "SUScheduledCheckInterval integer 86400" \
            "SUAutomaticallyUpdate bool true"; do
    k=${kv%% *}; rest=${kv#* }; t=${rest%% *}; v=${rest#* }
    /usr/libexec/PlistBuddy -c "Delete :$k" "$plist" 2>/dev/null || true
    /usr/libexec/PlistBuddy -c "Add :$k $t $v" "$plist"
  done
else
  echo "package: no Sparkle at $sparkle: the app ships without updates" >&2
fi
xattr -cr $app
bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")

sign() {
  if [[ $identity == - ]]; then
    codesign --sign - --force "$@"
  elif [[ $identity == "Developer ID Application:"* ]]; then
    codesign --sign "$identity" --force --timestamp "$@"
  else
    codesign --sign "$identity" --force "$@"
  fi
}

sign --identifier chrome_crashpad_handler --options=restrict,library,runtime,kill "$helpers/chrome_crashpad_handler"
for prefix in "" "Aperitif "; do
  base=${prefix% }
  [[ -n $prefix && ! -d "$helpers/Tsubasa Helper ($base).app" ]] && continue
  plain=${prefix:+"Tsubasa Helper ($base).app"}
  plain=${plain:-"Tsubasa Helper.app"}
  sign --identifier "$bundle_id.helper" --options restrict,library,runtime,kill "$helpers/$plain"
  sign --identifier "$bundle_id.helper.renderer" --options restrict,kill,runtime \
    --entitlements "$entitlements/helper-renderer-entitlements.plist" "$helpers/Tsubasa Helper (${prefix}Renderer).app"
  sign --identifier "$bundle_id.helper" --options restrict,kill,runtime \
    --entitlements "$entitlements/helper-gpu-entitlements.plist" "$helpers/Tsubasa Helper (${prefix}GPU).app"
  sign --identifier "$bundle_id.framework.AlertNotificationService" --options restrict,library,runtime,kill \
    "$helpers/Tsubasa Helper (${prefix}Alerts).app"
done
sign --identifier app_mode_loader --options restrict,library,runtime,kill "$helpers/app_mode_loader"
sign --identifier web_app_shortcut_copier --options restrict,library,runtime,kill "$helpers/web_app_shortcut_copier"
for dylib in "$framework/Libraries"/*.dylib; do
  sign --identifier "${${dylib:t}%.dylib}" "$dylib"
done
sign --identifier "$bundle_id.framework" "$framework"
sparkle_fw="$app/Contents/Frameworks/Sparkle.framework"
if [[ -d $sparkle_fw ]]; then
  sign --options runtime "$sparkle_fw/Versions/B/Autoupdate"
  sign --options runtime "$sparkle_fw/Versions/B/Updater.app"
  sign --options runtime "$sparkle_fw"
fi
sign --identifier "$bundle_id.cli" --options runtime "$app/Contents/Helpers/tsubasa"
# Tsubasa's UI: the browser loads it with library validation on, so it carries the same team.
sign --identifier "$bundle_id.ui" "$app/Contents/Frameworks/libtsubasa_mac.dylib"
app_entitlements="$entitlements/app-entitlements.plist"
profile=${TSUBASA_PROFILE:-$TSUBASA_CHROMIUM/signing/Tsubasa_Developer_ID.provisionprofile}
if [[ $identity == "Developer ID Application:"* ]]; then
  if [[ -f $profile ]]; then
    # The profile's own entitlements, as granted (application id, team, the web-browser key), added
    # to Chromium's; nothing it doesn't list.
    granted=$dist/profile.plist
    security cms -D -i "$profile" > $granted
    pb() { /usr/libexec/PlistBuddy -c "$1" "$2"; }
    team=$(pb 'Print :Entitlements:com.apple.developer.team-identifier' $granted)
    [[ $(pb 'Print :Entitlements:com.apple.application-identifier' $granted) == "$team.$bundle_id" ]] ||
      { echo "package: $profile isn't for $bundle_id" >&2; exit 1; }
    [[ $(pb 'Print :Entitlements:com.apple.developer.web-browser.public-key-credential' $granted) == true ]] ||
      { echo "package: $profile lacks the web-browser entitlement" >&2; exit 1; }
    app_entitlements=$dist/app-entitlements.plist
    cp "$entitlements/app-entitlements.plist" $app_entitlements
    pb "Add :com.apple.application-identifier string $team.$bundle_id" $app_entitlements
    pb "Add :com.apple.developer.team-identifier string $team" $app_entitlements
    pb 'Add :com.apple.developer.web-browser.public-key-credential bool true' $app_entitlements
    cp "$profile" "$app/Contents/embedded.provisionprofile"
    echo "package: with the web-browser entitlement (passkeys, iCloud Passwords)"
  else
    echo "package: no provisioning profile at $profile: no passkeys or iCloud Passwords helper" >&2
  fi
fi
sign --identifier "$bundle_id" --options restrict,library,runtime,kill \
  --entitlements "$app_entitlements" "$app"
codesign --verify --deep --strict "$app"
echo "package: $app (signed, verified)"

$install || exit 0
if pgrep -f "^/Applications/Tsubasa.app/Contents/MacOS/Tsubasa" >/dev/null; then
  echo "package: Tsubasa is running from /Applications: quit it (⌘Q) and run this again" >&2
  exit 1
fi
if [[ -d /Applications/Tsubasa.app ]]; then
  # The one before goes to the Trash (Finder can put it back).
  osascript -e 'tell application "Finder" to delete POSIX file "/Applications/Tsubasa.app"' >/dev/null
fi
ditto $app /Applications/Tsubasa.app
echo "package: installed /Applications/Tsubasa.app"
# Only the installed copy may answer links: the one just trashed, the build and dist/ copies have
# the same bundle id (see lsclean.sh).
$here/lsclean.sh
