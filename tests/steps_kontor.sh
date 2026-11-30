#!/bin/bash
# ufo.kit.KontorStepStore (`ufo step`) against a live kontor (doc/kit.md §6):
# an overlay upper kept under a key, found by HEAD, restored into an empty
# upper in the kernel's form — whiteouts, opaque dirs, modes, owners, mtimes.
#   AIML_BIN=/path/to/aiml KONTOR_DIR=../kontor UFO=./ufo tests/steps_kontor.sh
#   (KONTOR_BIN=<built kontor> instead of compiling kontor.aiml with AIML_BIN)
set -u
cd "$(dirname "$0")/.."
UFO="${UFO:-./ufo}"
AIML_BIN="${AIML_BIN:-aiml}"
KONTOR_DIR="${KONTOR_DIR:-../kontor}"
PORT="${PORT:-18342}"
WORK="$(mktemp -d)"; PIDS=""
trap 'kill $PIDS 2>/dev/null; rm -rf "$WORK"' EXIT
FAILS=0; PASSES=0
pass() { PASSES=$((PASSES + 1)); echo "  ok   $1"; }
fail() { FAILS=$((FAILS + 1)); echo "  FAIL $1"; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: got '$2' want '$3'"; fi; }
[ -f "$KONTOR_DIR/kontor.aiml" ] || [ -n "${KONTOR_BIN:-}" ] || { echo "SKIP: no kontor at $KONTOR_DIR"; exit 0; }
TOKEN=$(head -c 32 /dev/urandom | sha256sum | cut -d' ' -f1)
mkdir -p "$WORK/data"
if curl -s -o /dev/null "http://127.0.0.1:$PORT/"; then echo "FAIL port $PORT is in use"; exit 1; fi
if [ -n "${KONTOR_BIN:-}" ]; then
  (KONTOR_ADMIN_TOKEN="$TOKEN" exec "$KONTOR_BIN" "$PORT" "$WORK/data" > "$WORK/kontor.log" 2>&1) & PIDS="$!"
else
  (cd "$KONTOR_DIR" && KONTOR_ADMIN_TOKEN="$TOKEN" AIML_MEM_V3=1 exec "$AIML_BIN" kontor.aiml -- "$PORT" "$WORK/data" > "$WORK/kontor.log" 2>&1) & PIDS="$!"
fi
for _ in $(seq 150); do curl -s -o /dev/null "http://127.0.0.1:$PORT/api/health" && break; sleep 0.2; done
URL="http://127.0.0.1:$PORT"
export UFO_REGISTRY_TOKEN="$TOKEN"
KEY=$(printf 'stage one' | sha256sum | cut -d' ' -f1)
KEY2=$(printf 'stage two' | sha256sum | cut -d' ' -f1)

# An upper as the kernel leaves it.  Whiteouts and trusted.* need root; without
# it the upper has only ordinary entries and those checks are skipped.
U="$WORK/upper"; mkdir -p "$U/etc" "$U/opt/alt" "$U/srv/data" "$U/empty"
printf 'new\n' > "$U/etc/motd"
printf 'x\n' > "$U/opt/alt/only"
printf '#!/bin/sh\n' > "$U/srv/tool"; chmod 4755 "$U/srv/tool"
ln -s motd "$U/etc/link"
touch -d @1234567 "$U/etc/motd"
ROOT=0
xset() { python3 -c 'import os,sys; os.setxattr(sys.argv[1], sys.argv[2], sys.argv[3].encode())' "$@" 2>/dev/null; }
xget() { python3 -c '
import os, sys
try: print(os.getxattr(sys.argv[1], sys.argv[2], follow_symlinks=False).decode())
except OSError: print("")' "$1" "$2"; }
# mode 000, as overlayfs creates its whiteouts (a marker carries no mode)
if mknod -m 000 "$U/etc/gone" c 0 0 2>/dev/null && xset "$U/opt/alt" trusted.overlay.opaque y; then
  ROOT=1; chown 33:33 "$U/srv/data"
fi
listing() { (cd "$1" && find . -mindepth 1 | LC_ALL=C sort | while read -r p; do
  printf '%s %s %s %s\n' "$p" "$(stat -c '%F %a %u:%g %t:%T' "$p")" \
    "$( [ -f "$p" ] && [ ! -L "$p" ] && stat -c %Y "$p")" \
    "$(xget "$p" trusted.overlay.opaque)"; done); }

$UFO step has "$KEY" --registry "$URL"; check "has before keep: no" "$?" "1"
$UFO step keep "$KEY" "$U" --registry "$URL" > /dev/null 2>&1; check "keep exits 0" "$?" "0"
$UFO step has "$KEY" --registry "$URL"; check "has after keep: yes" "$?" "0"
$UFO step keep "$KEY" "$U" --registry "$URL" > "$WORK/again.log" 2>&1
check "keep again: exit 0, nothing pushed" "$? $(grep -c 'kept in' "$WORK/again.log")" "0 0"

R="$WORK/restored"; mkdir -p "$R/stale"; printf 'old' > "$R/stale/file"
$UFO step restore "$KEY" "$R" --registry "$URL" > /dev/null 2>&1; check "restore exits 0" "$?" "0"
check "restored upper = kept upper" "$(listing "$R")" "$(listing "$U")"
check "what was in the target is gone" "$([ -e "$R/stale" ] && echo there || echo gone)" "gone"
if [ "$ROOT" = 1 ]; then
  check "whiteout back as char 0:0" "$(stat -c '%F %t:%T' "$R/etc/gone")" "character special file 0:0"
  check "opaque dir back" "$(xget "$R/opt/alt" trusted.overlay.opaque)" "y"
  check "no marker files" "$(find "$R" -name '.wh.*' | wc -l)" "0"
else
  echo "  skip whiteout/opaque checks (mknod or trusted.* xattrs not permitted)"
fi
check "mtime kept" "$(stat -c %Y "$R/etc/motd")" "1234567"

# The same content under a second key: only the manifest is new.
BEFORE=$(find "$WORK/data/cas" -type f | wc -l)
$UFO step keep "$KEY2" "$U" --registry "$URL" > /dev/null 2>&1; check "second key kept" "$?" "0"
AFTER=$(find "$WORK/data/cas" -type f | wc -l)
# Same upper, same layer, same config, same manifest bytes: nothing new at all.
check "same upper under a second key: no new blob" "$((AFTER - BEFORE))" "0"

E="$WORK/emptyup"; mkdir -p "$E"
KEY3=$(printf 'nothing' | sha256sum | cut -d' ' -f1)
$UFO step keep "$KEY3" "$E" --registry "$URL" > /dev/null 2>&1; check "an empty upper is kept too" "$?" "0"
MISS=$(printf 'never' | sha256sum | cut -d' ' -f1)
mkdir -p "$WORK/m"; printf 'x' > "$WORK/m/f"
$UFO step restore "$MISS" "$WORK/m" --registry "$URL" > /dev/null 2>&1
check "restore of a missing key: exit 1, upper empty" "$? $(ls -A "$WORK/m" | wc -l)" "1 0"
check "a bad key is refused" "$($UFO step has ../x --registry "$URL" 2>&1 | grep -c '64 lowercase hex')" "1"
check "token in no output or log" "$(cat "$WORK"/*.log "$WORK/kontor.log" 2>/dev/null | grep -c "$TOKEN")" "0"

echo "$PASSES passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
