# Copyright 2026 The Tsubasa Authors
# Use of this source code is governed by a GPL-3.0 license.
#
# Where Tsubasa's build work lives, for every script here (sourced, zsh). A Chromium tree, its build
# and the caches need about 150 GB, ideally on a fast disk. The folder is, in order:
#
#   $TSUBASA_WORK                      if set
#   the first line of ~/.config/tsubasa/work
#   ~/tsubasa-work
#
# and holds:
#
#   chromium/ungoogled-macos     the ungoogled-chromium-macos tree (UG_ROOT picks another one)
#   chromium/logs  chromium/dist  chromium/vendor  chromium/tsubasa-extensions
#   cache/sccache  cache/tsubasa-target (Cargo's output, unless CARGO_TARGET_DIR is set)
if [[ -z ${TSUBASA_WORK:-} ]]; then
  if [[ -r $HOME/.config/tsubasa/work ]]; then
    TSUBASA_WORK=${$(head -1 $HOME/.config/tsubasa/work)/#\~/$HOME}
  else
    TSUBASA_WORK=$HOME/tsubasa-work
  fi
fi
export TSUBASA_WORK
TSUBASA_CHROMIUM=$TSUBASA_WORK/chromium
TSUBASA_CACHE=$TSUBASA_WORK/cache
export CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-$TSUBASA_CACHE/tsubasa-target}
