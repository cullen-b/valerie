#!/usr/bin/env bash
# Build our own CEF (the Chromium library behind chromium/) with H.264, HEVC and AAC, which the standard download leaves out.
# It takes the CEF commit that chromium/version.json pins and ends with an archive that scripts/build-chromium.sh can use.
#   scripts/build-cef.sh start     run it detached: it carries on after this shell or connection ends
#   scripts/build-cef.sh status    the stage, how far it is, and the last lines of the log
#   scripts/build-cef.sh stop      stop it; "start" carries on where it was
#   scripts/build-cef.sh run       run it here, in the foreground
# Everything (source, tools, caches, log) is in CEF_BUILD_ROOT, default ~/Library/Caches/valerie-cef-build. Nothing is installed
# elsewhere. Needs an Apple silicon Mac with Xcode, 16 GB of memory and about 100 GB of disk; takes many hours.
# JOBS (6) is how many compilers run at once: fewer when memory is short. MIN_FREE_GB (45): it stops when less disk is left.
# The recipe is CEF's own (tools/automate/automate-git.py, https://chromiumembedded.github.io/cef/automated_build_setup.html),
# in stages that can each be repeated.
set -euo pipefail
ROOT="${CEF_BUILD_ROOT:-$HOME/Library/Caches/valerie-cef-build}"
JOBS="${JOBS:-6}"
MIN_FREE_GB="${MIN_FREE_GB:-45}"
MIN_FREE_MEM="${MIN_FREE_MEM:-30}" # percent; other jobs on the build Mac need 30 to start
LOG="$ROOT/build.log" PIDFILE="$ROOT/build.pid" RECIPE="$ROOT/recipe"

running() { [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; }
case "${1:-}" in
  start)
    running && { echo "already running, pid $(cat "$PIDFILE")"; exit 0; }
    mkdir -p "$ROOT"
    FROM="$(cd "$(dirname "$0")/.." && pwd)"
    if [ "$FROM" != "$RECIPE" ]; then # a copy of its own, so the checkout may change or go
      rm -rf "$RECIPE"; mkdir -p "$RECIPE/scripts" "$RECIPE/chromium"
      cp "$FROM/scripts/build-cef.sh" "$RECIPE/scripts/"
      cp "$FROM/chromium/version.json" "$RECIPE/chromium/"
      cp -R "$FROM/chromium/patches" "$RECIPE/chromium/"
    fi
    # A session of its own: a remote shell that ends takes everything in its session along.
    PIDFILE="$PIDFILE" /usr/bin/perl -MPOSIX -e 'fork and exit; POSIX::setsid(); $SIG{HUP} = "IGNORE"; open(F, ">", $ENV{PIDFILE}); print F $$; close F; exec @ARGV' \
      /bin/bash "$RECIPE/scripts/build-cef.sh" run >>"$LOG" 2>&1 </dev/null
    sleep 1
    echo "started, pid $(cat "$PIDFILE"), log $LOG"
    exit 0 ;;
  status)
    running && echo "running, pid $(cat "$PIDFILE")" || echo "not running"
    cat "$ROOT/stage" 2>/dev/null || true
    df -g "$ROOT" | awk 'NR==2{print $4" GB free"}'
    tail -c 1500 "$LOG" | tr '\r' '\n' | tail -8
    exit 0 ;;
  stop)
    running || { echo "not running"; exit 0; }
    kill "$(cat "$PIDFILE")"; echo stopping; exit 0 ;;
  run) ;;
  *) sed -n 2,14p "$0"; exit 2 ;;
esac

cd "$(dirname "$0")/.."
RECIPE="$PWD"
pin() { plutil -extract "$1" raw -o - chromium/version.json; }
CEF=$(pin cef)
COMMIT=$(sed -E 's/.*\+g([0-9a-f]+)\+.*/\1/' <<<"$CEF") CHROMIUM=${CEF##*chromium-}
BRANCH=$(cut -d. -f3 <<<"$CHROMIUM")
STATE="$ROOT/state/$CEF" SRC="$ROOT/chromium/src" OUT="$ROOT/chromium/src/out/Release_GN_arm64" DT="$ROOT/depot_tools"
mkdir -p "$STATE" "$ROOT/home" "$ROOT/chromium"

# Chromium's tools keep caches in the home folder; this one keeps them here.
export HOME="$ROOT/home" CIPD_CACHE_DIR="$ROOT/cipd" VPYTHON_VIRTUALENV_ROOT="$ROOT/vpython" CARGO_HOME="$ROOT/cargo" XDG_CACHE_HOME="$ROOT/cache"
export DEPOT_TOOLS_UPDATE=0 DEPOT_TOOLS_METRICS=0
export PATH="$DT:/usr/bin:/bin:/usr/sbin:/sbin"

# How this build differs from the standard one: the two codec arguments, no debug symbols, and Apple's H.264 encoder in place of
# OpenH264. "official" is the optimized build that the standard download is too.
export GN_DEFINES="is_official_build=true proprietary_codecs=true ffmpeg_branding=Chrome media_use_openh264=false symbol_level=0 enable_dsyms=false treat_warnings_as_errors=false use_siso=false"
# Apple's shader compiler, which Xcode no longer brings along: the Mac's own if it has it, else a copy in this folder.
METAL="$ROOT/metal/Metal.xctoolchain/usr/bin"
xcrun metal --version >/dev/null 2>&1 || GN_DEFINES+=" angle_metal_toolchain_dir=$METAL"
export GN_OUT_CONFIGS=Release_GN_arm64

say() { echo "[$(date '+%m-%d %H:%M:%S')] $*"; }
stage() { echo "stage: $1 (since $(date '+%m-%d %H:%M'))" > "$ROOT/stage"; say "==== $1"; }
finished() { [ -f "$STATE/$1" ]; }
finish() { date > "$STATE/$1"; say "$1 finished"; }
free_gb() { df -g "$ROOT" | awk 'NR==2{print $4}'; }
free_mem() { sysctl -n kern.memorystatus_level; }
on_power() { pmset -g batt | grep -q "AC Power"; }

caffeinate -i -w $$ &
set -m # each command gets a process group, so that all of it can be stopped
CHILD=
trap '[ -n "$CHILD" ] && kill -INT -- -$CHILD 2>/dev/null; sleep 5; say stopped; echo "stopped" >> "$ROOT/stage"; exit 130' TERM INT

# Runs one command at low priority, and ends everything when the disk fills up.
gently() {
  nice -n 15 "$@" & CHILD=$!
  while kill -0 $CHILD 2>/dev/null; do
    if [ "$(free_gb)" -lt "$MIN_FREE_GB" ]; then say "less than $MIN_FREE_GB GB of disk left: stopping"; kill -- -$CHILD; echo "stopped: disk" >> "$ROOT/stage"; exit 3; fi
    sleep 15 & wait $! || true
  done
  local status=0; wait $CHILD || status=$?; CHILD=; return $status
}

# Runs a download until it works: a dropped connection only costs a retry.
again() {
  local try
  for try in $(seq 1 30); do
    "$@" && return 0
    say "trying again in 2 minutes ($try): $1 $2"; sleep 120 & wait $! || true
  done
  say "gave up: $*"; return 1
}
copy_of() { git -C "$2" rev-parse -q --verify HEAD >/dev/null 2>&1 || { rm -rf "$2" "$2.part" && git clone -q "$1" "$2.part" && mv "$2.part" "$2"; }; }

# Runs a download until it works: a dropped connection only costs a retry.
again() {
  local try
  for try in $(seq 1 30); do
    "$@" && return 0
    say "trying again in 2 minutes ($try): $1 $2"; sleep 120 & wait $! || true
  done
  say "gave up: $*"; return 1
}
copy_of() { git -C "$2" rev-parse -q --verify HEAD >/dev/null 2>&1 || { rm -rf "$2" "$2.part" && git clone -q "$1" "$2.part" && mv "$2.part" "$2"; }; }

# ---- Tools, at the versions that this CEF names ----
if ! finished tools; then
  stage tools
  [ -d "$DT/.git" ] || rm -rf "$DT"
  again copy_of https://chromium.googlesource.com/chromium/tools/depot_tools.git "$DT"
  again copy_of https://github.com/chromiumembedded/cef.git "$ROOT/cef"
  again git -C "$ROOT/cef" fetch -q origin
  git -C "$ROOT/cef" checkout -q --force "$COMMIT"
  again git -C "$DT" fetch -q origin
  git -C "$DT" checkout -q --force "$(sed -n "s/.*'depot_tools_checkout': '\(.*\)'.*/\1/p" "$ROOT/cef/CHROMIUM_BUILD_COMPATIBILITY.txt")"
  grep -q "refs/tags/$CHROMIUM'" "$ROOT/cef/CHROMIUM_BUILD_COMPATIBILITY.txt" || { say "CEF $COMMIT isn't made for Chromium $CHROMIUM"; exit 1; }
  (cd "$DT" && again ./ensure_bootstrap)
  finish tools
fi
export PATH="$DT/python-bin:$PATH"
PY="$DT/python-bin/python3"

if [[ "$GN_DEFINES" == *angle_metal_toolchain_dir* ]] && ! "$METAL/metal" --version >/dev/null 2>&1; then
  stage "shader compiler"
  rm -rf "$ROOT/metal"; mkdir -p "$ROOT/metal/mnt"
  again xcodebuild -downloadComponent MetalToolchain -exportPath "$ROOT/metal"
  # That installs it for the whole Mac too, which nobody asked for.
  xcodebuild -deleteComponent MetalToolchain
  hdiutil attach -nobrowse -readonly -mountpoint "$ROOT/metal/mnt" "$ROOT"/metal/*.exportedBundle/Restore/*.dmg
  ditto "$ROOT/metal/mnt/Metal.xctoolchain" "$ROOT/metal/Metal.xctoolchain"
  hdiutil detach "$ROOT/metal/mnt"
  rm -rf "$ROOT"/metal/*.exportedBundle "$ROOT/metal/mnt"
  "$METAL/metal" --version
fi

if [[ "$GN_DEFINES" == *angle_metal_toolchain_dir* ]] && ! "$METAL/metal" --version >/dev/null 2>&1; then
  stage "shader compiler"
  rm -rf "$ROOT/metal"; mkdir -p "$ROOT/metal/mnt"
  again xcodebuild -downloadComponent MetalToolchain -exportPath "$ROOT/metal"
  # That installs it for the whole Mac too, which nobody asked for.
  xcodebuild -deleteComponent MetalToolchain
  hdiutil attach -nobrowse -readonly -mountpoint "$ROOT/metal/mnt" "$ROOT"/metal/*.exportedBundle/Restore/*.dmg
  ditto "$ROOT/metal/mnt/Metal.xctoolchain" "$ROOT/metal/Metal.xctoolchain"
  hdiutil detach "$ROOT/metal/mnt"
  rm -rf "$ROOT"/metal/*.exportedBundle "$ROOT/metal/mnt"
  "$METAL/metal" --version
fi

# ---- Chromium's source, without its history. A dropped connection only costs a retry. ----
if ! finished source; then
  stage source
  if [ "$(cat "$ROOT/chromium/for" 2>/dev/null)" != "$CHROMIUM" ]; then
    rm -rf "$SRC" "$ROOT/chromium/.gclient"*
    cat > "$ROOT/chromium/.gclient" <<GCLIENT
solutions = [{'managed': False, 'name': 'src', 'url': 'https://chromium.googlesource.com/chromium/src.git@$CHROMIUM',
  'custom_vars': {'checkout_pgo_profiles': True}, 'custom_deps': {}, 'deps_file': 'DEPS', 'safesync_url': ''}]
GCLIENT
    echo "$CHROMIUM" > "$ROOT/chromium/for"
  fi
  cd "$ROOT/chromium"
  for try in $(seq 1 30); do
    gently "$DT/gclient" sync --nohooks --no-history --force -j 6 && break
    [ "$try" = 30 ] && { say "couldn't get the source"; exit 1; }
    say "trying again in 2 minutes ($try)"; sleep 120
  done
  finish source
fi

# PDFium's test files, which nothing here builds: some imitate attacks, so malware scanners raise an alarm about them.
rm -rf "$SRC/third_party/pdfium/testing/resources"

# ---- CEF's changes to it, Chromium's own set-up steps, and ours ----
if ! finished prepared; then
  stage prepare
  rm -rf "$SRC/cef"; cp -R "$ROOT/cef" "$SRC/cef"
  cd "$SRC"
  for p in DEPS runhooks; do
    [ ! -f "cef/patch/patches/$p.patch" ] || "$PY" cef/tools/patcher.py --patch-file "$SRC/cef/patch/patches/$p" --patch-dir "$SRC"
  done
  cd "$ROOT/chromium"; gently "$DT/gclient" runhooks
  cd "$SRC/cef"; "$PY" tools/version_manager.py -a
  finish prepared
fi
if ! finished configured || [ -n "${RECONFIGURE:-}" ]; then
  stage configure
  for p in "$RECIPE"/chromium/patches/*.patch; do
    if git -C "$SRC" apply --reverse --check "$p" 2>/dev/null; then say "$(basename "$p") is in already"
    else git -C "$SRC" apply "$p"; say "applied $(basename "$p")"; fi
  done
  mkdir -p "$SRC/out"
  (cd "$SRC/cef" && gently "$PY" tools/gclient_hook.py)
  cat "$OUT/args.gn"
  finish configured
fi

# ---- Compile. Ninja carries on where it was, so stopping it costs only the few files in hand. ----
if ! finished built; then
  stage compile
  cd "$SRC"
  jobs=$JOBS
  while :; do
    until on_power && [ "$(free_mem)" -ge 15 ]; do say "waiting: on battery, or memory is short"; sleep 300 & wait $! || true; done
    say "compiling with $jobs at once, $(free_mem)% of memory and $(free_gb) GB of disk free"
    nice -n 15 third_party/ninja/ninja -C "$OUT" -j "$jobs" cefclient & CHILD=$!
    low=0 high=0 again=
    while kill -0 $CHILD 2>/dev/null; do
      sleep 30 & wait $! || true
      mem=$(free_mem)
      [ "$mem" -lt "$MIN_FREE_MEM" ] && low=$((low + 1)) || low=0
      [ "$mem" -ge 50 ] && high=$((high + 1)) || high=0
      if [ "$(free_gb)" -lt "$MIN_FREE_GB" ]; then say "less than $MIN_FREE_GB GB of disk left: stopping"; kill -INT $CHILD; wait $CHILD || true; echo "stopped: disk" >> "$ROOT/stage"; exit 3; fi
      on_power || again=1
      # The last link takes much memory whatever -j says, so it's left alone.
      if pgrep -qx 'ld64.lld|lld'; then [ -z "$again" ] && continue; fi
      if [ $low -ge 4 ] && [ "$jobs" -gt 2 ]; then jobs=$((jobs - 1)) again=1; fi
      if [ $high -ge 20 ] && [ "$jobs" -lt "$JOBS" ]; then jobs=$((jobs + 1)) again=1; fi
      [ -n "$again" ] && { kill -INT $CHILD 2>/dev/null || true; break; }
    done
    status=0; wait $CHILD || status=$?; CHILD=
    [ -n "$again" ] && continue
    [ $status = 0 ] && break
    say "the compiler stopped with an error ($status)"; echo "failed: compile" >> "$ROOT/stage"; exit 1
  done
  finish built
fi

# ---- Pack it as CEF does, and name its hash ----
stage pack
cd "$SRC/cef/tools"
DIST="$ROOT/dist"; mkdir -p "$DIST"
gently "$PY" make_distrib.py --output-dir "$DIST" --allow-partial --ninja-build --arm64-build --minimal --no-docs --no-symbols --no-archive
NAME="cef_binary_${CEF}_macosarm64_minimal"
[ -d "$DIST/$NAME" ] || { say "expected $NAME, got: $(ls "$DIST")"; exit 1; }
sed "s|$ROOT|\$ROOT|g" "$OUT/args.gn" > "$DIST/$NAME/args.gn" # how it was built, without this Mac's folders
! grep -rqF "$ROOT" "$DIST/$NAME" || { say "the archive names this Mac's folders"; exit 1; }
(cd "$DIST" && gently tar -cJf "$NAME.tar.xz.part" --options 'xz:compression-level=9,xz:threads=4' --uid 0 --gid 0 --uname root --gname wheel "$NAME" && mv "$NAME.tar.xz.part" "$NAME.tar.xz")
shasum -a 256 "$DIST/$NAME.tar.xz" | tee "$DIST/$NAME.sha256"
echo "finished ($(date '+%m-%d %H:%M'))" >> "$ROOT/stage"
say "finished: $DIST/$NAME.tar.xz"
