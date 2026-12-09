#!/bin/zsh
# Prepares ungoogled-chromium's source for Tsubasa's trial (branch ungoogled-base), up to but not
# including any compiling: the steps of ungoogled-chromium-macos's build.sh before gn/ninja.
# Usage: caffeinate -ims zsh chromium/ungoogled-prep.sh
#   UG_ROOT=<ungoogled-chromium-macos checkout> for another tree (a new Chromium version beside the
#   current one); default $TSUBASA_WORK/chromium/ungoogled-macos (chromium/env.sh).
# Log: logs/ungoogled-prep.log; steps in logs/<tree>-prep.status
source ${0:A:h}/env.sh
cd ${UG_ROOT:-$TSUBASA_CHROMIUM/ungoogled-macos} || exit 1
mkdir -p $TSUBASA_CHROMIUM/logs
statusfile=$TSUBASA_CHROMIUM/logs/${PWD:t}-prep.status
export PATH="/opt/homebrew/opt/python@3.13/libexec/bin:/opt/homebrew/bin:$PATH"
stamp() { date '+%Y-%m-%d %H:%M:%S'; }
step() { echo "\n=== $(stamp) $1 ===\n"; echo "$(stamp) $1" >> "$statusfile"; }
fail() { step "FAILED: $1"; osascript -e "display notification \"$1\" with title \"ungoogled-chromium prep\"" 2>/dev/null; exit 1; }
: > "$statusfile"
root=$PWD; src=$root/build/src; main=$root/ungoogled-chromium
command -v go >/dev/null || fail "needs Go for Dawn (brew install go)"
mkdir -p build/download_cache

step "download + unpack Chromium $(cat $main/chromium_version.txt) source (archive) and general resources"
./retrieve_and_unpack_resource.py -d -g arm64 || fail "source download/unpack"
mkdir -p "$src/out/Default"

step "prune binaries"
python3 "$main/utils/prune_binaries.py" "$src" "$main/pruning.list" || fail "pruning"
step "apply ungoogled-chromium + macOS patches"
python3 "$main/utils/patches.py" apply "$src" "$main/patches" "$root/patches" || fail "patches"
step "domain substitution"
python3 "$main/utils/domain_substitution.py" apply -r "$main/domain_regex.list" \
  -f "$main/domain_substitution.list" -c "$root/build/domsubcache.tar.gz" "$src" || fail "domain substitution"

step "build flags (args.gn)"
cat "$main/flags.gn" "$root/flags.macos.gn" > "$src/out/Default/args.gn"
echo 'target_cpu = "arm64"' >> "$src/out/Default/args.gn"

step "platform resources (clang/LLVM, Node, Rust)"
mkdir -p "$src/third_party/llvm-build/Release+Asserts" "$src/third_party/rust-toolchain/bin"
./retrieve_and_unpack_resource.py -p arm64 || fail "platform resources"

step "PGO profile (mac-arm; the source archive has only Linux's)"
pgo=$(cat "$src/chrome/build/mac-arm.pgo.txt")
if [[ ! -s "$src/chrome/build/pgo_profiles/$pgo" ]]; then
  curl -sSf -o "$src/chrome/build/pgo_profiles/$pgo.part" \
    "https://storage.googleapis.com/chromium-optimization-profiles/pgo_profiles/$pgo" || fail "PGO profile"
  mv "$src/chrome/build/pgo_profiles/$pgo.part" "$src/chrome/build/pgo_profiles/$pgo"
fi

step "DONE: source ready in $src (nothing compiled; next: gn bootstrap, bindgen, crubit, then Tsubasa's patches)"
osascript -e 'display notification "Source ready, nothing compiled" with title "ungoogled-chromium prep"' 2>/dev/null
