#!/bin/zsh
# Dev build of ungoogled-chromium for Tsubasa's trial (branch ungoogled-base): the rest of
# ungoogled-chromium-macos's build.sh after ungoogled-prep.sh (esbuild link, gn bootstrap, bindgen,
# crubit, gn gen, ninja), with Helium-style dev args: component build, sccache, no PGO or ThinLTO.
# Usage: caffeinate -ims zsh chromium/ungoogled-build.sh [--skip-tools] [--release]
#   --skip-tools: gn/bindgen/crubit already built; only rewrite args, gn gen and build.
#   --release: ungoogled's own release args (official, PGO, ThinLTO) + sccache, in out/Release.
#   --gen-only: stop after gn gen (checks the args and the tree in seconds, builds nothing), in
#     out/<Default|Release>Check: gn gen in the real out dir rewrites build.ninja, and the next build
#     then redoes the credits page and what embeds it, and relinks.
# Log: logs/ungoogled-build.log (by the caller); steps in logs/ungoogled-build.status
# UG_ROOT: another tree (a new Chromium version beside the current one).
repo=${0:A:h:h}
source ${0:A:h}/env.sh
cd ${UG_ROOT:-$TSUBASA_CHROMIUM/ungoogled-macos} || exit 1
mkdir -p $TSUBASA_CHROMIUM/logs $TSUBASA_CACHE/sccache
statusfile=$TSUBASA_CHROMIUM/logs/ungoogled-build.status
export PATH="/opt/homebrew/opt/python@3.13/libexec/bin:/opt/homebrew/bin:$HOME/.nvm/versions/node/v22.19.0/bin:$PATH"
export SCCACHE_DIR=$TSUBASA_CACHE/sccache
export SCCACHE_CACHE_SIZE=150G
# Cache keys without the tree's own folder: clang's headers come by full path from inside the tree,
# so without this a tree that moved, or a new version's tree beside it, finds nothing it already
# compiled. A tree whose cache was filled before this (build/.sccache-no-basedirs: the 158 tree)
# keeps the old keys, or its entries would all miss. Never rename a built tree: ninja keeps full
# paths too (`ungoogled-macos` is a link to the current one: change the link instead).
if [[ ! -e build/.sccache-no-basedirs ]]; then
  export SCCACHE_BASEDIRS=$(pwd -P)/build/src
fi
# The server reads these when it starts: start it afresh, so one left from another shell (another
# cache folder, other keys) doesn't serve this build.
sccache --stop-server >/dev/null 2>&1
sccache --start-server >/dev/null 2>&1
# The macOS 27 SDK's .tbd targets (arm64e.x1-macos, no plain arm64) are unknown to ungoogled's
# LLVM 23 (lld: "unknown target"), so use the Command Line Tools' 26.5 SDK, like build.sh's -s.
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
export SDKROOT=$sdk
stamp() { date '+%Y-%m-%d %H:%M:%S'; }
step() { echo "\n=== $(stamp) $1 ===\n"; echo "$(stamp) $1" >> "$statusfile"; }
notify() { osascript -e "display notification \"$1\" with title \"ungoogled-chromium build\"" 2>/dev/null; }
fail() { step "FAILED: $1"; notify "$1"; exit 1; }
: > "$statusfile"
skip_tools=false; release=false; gen_only=false
for a in "$@"; do case $a in --skip-tools) skip_tools=true;; --release) release=true;; --gen-only) gen_only=true;; *) fail "unknown option $a";; esac; done
dir=Default; $release && dir=Release
$gen_only && dir=${dir}Check
root=$PWD; src=$root/build/src; main=$root/ungoogled-chromium; out=$src/out/$dir
mkdir -p "$out"
cd "$src" || exit 1

if ! $skip_tools; then
  step "esbuild for devtools-frontend ($(esbuild --version))"
  v="$(esbuild --version)"; mod="$root/build/esbuild-node/node_modules/esbuild"
  if [[ ! -f "$mod/package.json" ]] || [[ "$(node -p 'require(process.argv[1]).version' "$mod/package.json")" != "$v" ]]; then
    npm install --prefix "$root/build/esbuild-node" --no-save --package-lock=false --no-bin-links \
      --ignore-scripts --omit=optional --no-audit --no-fund "esbuild@$v" || fail "esbuild npm install"
  fi
  rm -rf third_party/devtools-frontend/src/node_modules/esbuild
  ln -s "$mod" third_party/devtools-frontend/src/node_modules/esbuild

  step "gn bootstrap"
  # CXX set: since 159, gn's gen.py otherwise fetches a pinned clang with cipd (not in the
  # source archive); the system clang++ builds gn just as well.
  CXX=${CXX:-clang++} ./tools/gn/bootstrap/bootstrap.py -o out/Default/gn --skip-generate-buildfiles ||
    fail "gn bootstrap"
  step "bindgen"
  ./tools/rust/build_bindgen.py --skip-test || fail "bindgen"
  step "crubit"
  "$root/build_crubit.sh" || fail "crubit"
fi

if $release; then
  step "args.gn (release: ungoogled's official args, sccache)"
  # ungoogled's flags as they ship (flags.macos.gn's chrome_pgo_phase=2 overrides flags.gn's 0).
  cat "$main/flags.gn" "$root/flags.macos.gn" | grep -v '^chrome_pgo_phase' > "$out/args.gn"
  cat >> "$out/args.gn" <<'EOF'
target_cpu = "arm64"
chrome_pgo_phase = 2
cc_wrapper = "sccache"
EOF
else
  step "args.gn (dev: component, sccache)"
  # ungoogled's flags, then dev overrides: no official build, PGO or ThinLTO; component build; sccache.
  cat "$main/flags.gn" "$root/flags.macos.gn" \
    | grep -v -e '^is_official_build' -e '^chrome_pgo_phase' -e '^use_thin_lto' -e '^symbol_level' > "$out/args.gn"
  cat >> "$out/args.gn" <<'EOF'
target_cpu = "arm64"
is_component_build = true
chrome_pgo_phase = 0
symbol_level = 1
v8_symbol_level = 0
cc_wrapper = "sccache"
EOF
fi
# Chromium's sdk_inputs action wants the SDK path inside root_build_dir.
mkdir -p "$out/sdk"; ln -sfn "$sdk" "$out/sdk/selected_macos_sdk"
echo "mac_sdk_path = \"//out/$dir/sdk/selected_macos_sdk\"" >> "$out/args.gn"

step "gn gen"
./out/Default/gn gen out/$dir --fail-on-unused-args || fail "gn gen"
if $gen_only; then
  step "DONE: gn gen only ($out)"
  exit 0
fi

step "build: chrome + chromedriver"
start=$SECONDS
# Blink's binding generators each start a pool of cpu_count Python workers; with ninja's 14 jobs
# that was ~150 processes, which starved WindowServer (watchdog crash, 2026-12-07). Python 3.13's
# PYTHON_CPU_COUNT caps each pool; ninja runs below normal priority with fewer jobs.
export PYTHON_CPU_COUNT=${PYTHON_CPU_COUNT:-2}
nice -n 10 ninja -C out/$dir -j ${NINJA_JOBS:-10} -k 0 chrome chromedriver
rc=$?
mins=$(( (SECONDS - start) / 60 ))
sccache --show-stats 2>/dev/null | head -5
if [ $rc -eq 0 ]; then
  app="$(sed -n 's/^PRODUCT_FULLNAME=//p' chrome/app/theme/chromium/BRANDING).app"
  # The build has no Tsubasa UI inside: never the copy macOS starts for a clicked link (lsclean.sh).
  $repo/chromium/lsclean.sh || true
  step "DONE in ${mins} min: $out/$app"; notify "Build finished in ${mins} min"
else
  step "FAILED in build after ${mins} min (exit $rc)"; notify "Build failed after ${mins} min"
fi
exit $rc
