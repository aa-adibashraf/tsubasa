#!/bin/zsh
# Copyright 2026 The Tsubasa Authors
# Use of this source code is governed by a GPL-3.0 license.
#
# A public release on GitHub: the dmg people download, and the update every installed copy gets.
# Two steps, so nothing goes out until it's been looked at:
#
#   chromium/release.sh prepare          package the release build with the Developer ID, notarize it,
#                                        and make releases/<tag>/: Tsubasa.dmg, Tsubasa-<build>.zip
#                                        and appcast.xml (Sparkle's feed, signed with the EdDSA key
#                                        "tsubasa" in the login keychain)
#   chromium/release.sh publish <tag>    upload them as a GitHub release, marked latest
#
# Installed copies read their feed from releases/latest/download/appcast.xml (package.sh puts that
# address in the app), so the newest release is always the update. The site's Download button
# (releases/latest/download/Tsubasa.dmg) follows it too. The release must stay "latest": anything
# else released in this repo (an iPhone build) needs --latest=false.
#
# TSUBASA_RELEASE_REPO (default aa-adibashraf/tsubasa) picks the repo; TSUBASA_IDENTITY the signing
# identity (default: the keychain's Developer ID Application); the notary profile is "tsubasa"
# (xcrun notarytool store-credentials tsubasa).
set -e
here=${0:A:h}
source $here/env.sh
gh_repo=${TSUBASA_RELEASE_REPO:-aa-adibashraf/tsubasa}
sparkle=$TSUBASA_CHROMIUM/vendor/Sparkle-2.10.1
releases=$TSUBASA_CHROMIUM/releases

notarize() {  # a .zip or .dmg
  local log; log=$(xcrun notarytool submit "$1" --keychain-profile tsubasa --wait 2>&1); echo "$log"
  [[ $log == *"status: Accepted"* ]] ||
    { echo "release: notarization of ${1:t} failed (xcrun notarytool log <id> --keychain-profile tsubasa)" >&2; exit 1; }
}

# The feed of the one zip in a folder. Copies a few releases old get only what changed (a .delta,
# about a tenth of the size): made against the last releases' own zips, which are only borrowed.
# Anyone further behind, or whose copy doesn't match, gets the zip.
make_feed() {  # folder tag generate_appcast's key arguments…
  local feed=$1 tag=$2; shift 2
  local new=$(/bin/ls $feed/*.zip) old
  setopt local_options null_glob
  local -a before=($releases/v*/feed/Tsubasa-*.zip(om)) borrowed=()
  for old in $before; do
    [[ ${old:t} == ${new:t} || -e $feed/${old:t} ]] && continue
    cp -c $old $feed/ 2>/dev/null || cp $old $feed/
    borrowed+=$feed/${old:t}
    (( $#borrowed == ${TSUBASA_DELTAS:-3} )) && break
  done
  $sparkle/bin/generate_appcast "$@" --maximum-versions 1 --maximum-deltas ${TSUBASA_DELTAS:-3} --link https://tsubasa.download \
    --download-url-prefix "https://github.com/$gh_repo/releases/download/$tag/" $feed
  rm -rf $borrowed $feed/old_updates
}

case ${1:-} in
prepare)
  identity=${TSUBASA_IDENTITY:-$(security find-identity -v -p codesigning | sed -nE 's/.*"(Developer ID Application: [^"]+)".*/\1/p' | head -1)}
  [[ -n $identity ]] || { echo "release: no Developer ID Application identity in the keychain" >&2; exit 1; }
  [[ -x $sparkle/bin/generate_appcast ]] || { echo "release: no Sparkle tools at $sparkle" >&2; exit 1; }
  # The tag: the date, then .2, .3 … for another release the same day.
  tag=v$(date +%Y.%m.%d); n=1
  while [[ -d $releases/$tag ]] || gh release view $tag -R $gh_repo >/dev/null 2>&1; do
    n=$((n + 1)); tag=v$(date +%Y.%m.%d).$n
  done
  zsh $here/package.sh --identity "$identity" --no-install
  app=$(/bin/ls -d $TSUBASA_CHROMIUM/dist/*/Tsubasa.app | tail -1)
  feed=$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$app/Contents/Info.plist")
  [[ $feed == https://github.com/$gh_repo/releases/latest/download/appcast.xml ]] ||
    { echo "release: the app reads its updates from $feed, not this repo's latest release" >&2; exit 1; }
  build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")
  chromium=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
  out=$releases/$tag; mkdir -p $out/feed

  echo "release: notarizing the app"
  ditto -c -k --keepParent "$app" $out/notarize.zip
  notarize $out/notarize.zip; rm $out/notarize.zip
  xcrun stapler staple "$app"

  # The update (a zip of the app, as Sparkle wants) and its feed, alone in feed/: generate_appcast
  # takes every archive it finds there.
  ditto -c -k --sequesterRsrc --keepParent "$app" $out/feed/Tsubasa-$build.zip
  make_feed $out/feed $tag --account tsubasa

  echo "release: the dmg"
  stage=$out/dmg; mkdir -p $stage
  ditto "$app" $stage/Tsubasa.app
  ln -s /Applications $stage/Applications
  hdiutil create -quiet -volname Tsubasa -srcfolder $stage -fs APFS -format ULFO $out/Tsubasa.dmg
  rm -rf $stage
  codesign --sign "$identity" --timestamp $out/Tsubasa.dmg
  notarize $out/Tsubasa.dmg
  xcrun stapler staple $out/Tsubasa.dmg

  cat > $out/notes.md <<EOF
Tsubasa for macOS 14 or later on Apple silicon, on Chromium $chromium.

Download **Tsubasa.dmg** and drag Tsubasa to Applications. Installed copies update themselves.
EOF
  echo "$tag" > $out/tag
  echo "release: $out ready ($tag: Chromium $chromium, build $build)"
  echo "release: look it over, then: chromium/release.sh publish $tag"
  ;;
publish)
  tag=${2:?release.sh publish <tag>}
  out=$releases/$tag
  [[ -f $out/Tsubasa.dmg && -f $out/feed/appcast.xml ]] || { echo "release: $out isn't prepared" >&2; exit 1; }
  xcrun stapler validate -q $out/Tsubasa.dmg
  gh release create $tag -R $gh_repo --title "Tsubasa ${tag#v}" --notes-file $out/notes.md --latest \
    $out/Tsubasa.dmg $out/feed/*.zip $out/feed/*.delta(N) $out/feed/appcast.xml
  echo "release: https://github.com/$gh_repo/releases/tag/$tag"
  ;;
*)
  echo "release.sh prepare | publish <tag>" >&2; exit 2 ;;
esac
