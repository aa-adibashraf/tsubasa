# Tsubasa's dev commands, on ungoogled-chromium (the base since 2026-11-25). zsh:
#   source tsubasa/scripts/dev.sh
#
#   ug build      the dev build (out/Default: component, sccache), after a change to the patches
#   ug release    the release build (out/Release: official, ThinLTO, PGO; ~3 h; only on the
#                 person's word)
#   ug check      gn gen of the release args in out/ReleaseCheck: the args and the tree in seconds,
#                 nothing built (out/Release itself is left alone)
#   ug quilt ...  quilt in build/src on Tsubasa's patches, which live in this repo
#                 (chromium/patches/series): `ug quilt top`, `ug quilt add FILE`, `ug quilt refresh`
#   ug run        look.sh: Tsubasa over the dev build, on the main screen (for the person to look)
#   ug brand      the names (Chromium → Tsubasa in the UI text) and icons into the tree;
#   ug unbrand    puts the original names back (from build/namesubs.tar.gz)
#
# The patches sit under the name substitution and icons: none of them touches a string file, so
# quilt pops and pushes them with the names in place.

_tsubasa_root="${${(%):-%x}:A:h:h:h}"   # the repo
source $_tsubasa_root/chromium/env.sh
# UG_ROOT: another ungoogled-chromium-macos tree (a new Chromium version prepared beside this one).
_ug_root=${UG_ROOT:-$TSUBASA_CHROMIUM/ungoogled-macos}
_ug_src=$_ug_root/build/src

ug() {
  local what=$1
  shift 2>/dev/null
  case $what in
    build) caffeinate -ims zsh $_tsubasa_root/chromium/ungoogled-build.sh --skip-tools "$@" ;;
    release) caffeinate -ims zsh $_tsubasa_root/chromium/ungoogled-build.sh --skip-tools --release "$@" ;;
    check) zsh $_tsubasa_root/chromium/ungoogled-build.sh --skip-tools --release --gen-only ;;
    quilt) (builtin cd $_ug_src && QUILT_PATCHES=$_tsubasa_root/chromium/patches quilt "$@") ;;
    run) $_tsubasa_root/tsubasa/scripts/look.sh "$@" ;;
    brand)
      if [[ -e $_ug_root/build/namesubs.tar.gz ]]; then
        echo "names: already substituted ($_ug_root/build/namesubs.tar.gz exists)"
      else
        python3 -I $_tsubasa_root/tsubasa/branding/name_substitution.py sub $_ug_src --backup $_ug_root/build/namesubs.tar.gz | tail -1
      fi
      $_tsubasa_root/tsubasa/branding/apply.sh $_ug_src
      ;;
    unbrand) python3 -I $_tsubasa_root/tsubasa/branding/name_substitution.py restore $_ug_src --backup $_ug_root/build/namesubs.tar.gz ;;
    *) echo "ug build | release | check | quilt ... | run | brand | unbrand" >&2; return 1 ;;
  esac
}
