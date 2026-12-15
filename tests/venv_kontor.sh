#!/bin/bash
# ufo venv push / deploy against a live kontor (doc/venv.md), and the image that
# `aiml venv … publish --oci` writes (aiml spec/68 §11) deployed by ufo.
#   AIML_BIN=/path/to/aiml KONTOR_DIR=../kontor UFO=./ufo tests/venv_kontor.sh
#   (KONTOR_BIN=/path/to/kontor instead of KONTOR_DIR: a built kontor)
set -u
cd "$(dirname "$0")/.."
UFO="$(readlink -f "${UFO:-./ufo}")"
AIML_BIN="${AIML_BIN:-aiml}"
KONTOR_DIR="${KONTOR_DIR:-../kontor}"
PORT="${PORT:-18342}"
WORK="$(mktemp -d)"; PIDS=""
trap 'kill $PIDS 2>/dev/null; rm -rf "$WORK"' EXIT
FAILS=0; PASSES=0
pass() { PASSES=$((PASSES + 1)); echo "  ok   $1"; }
fail() { FAILS=$((FAILS + 1)); echo "  FAIL $1"; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: got '$2' want '$3'"; fi; }
TOKEN=$(head -c 32 /dev/urandom | sha256sum | cut -d' ' -f1)
mkdir -p "$WORK/data"
if curl -s -o /dev/null "http://127.0.0.1:$PORT/"; then echo "FAIL port $PORT is in use"; exit 1; fi
if [ -n "${KONTOR_BIN:-}" ]; then
  (KONTOR_ADMIN_TOKEN="$TOKEN" exec "$KONTOR_BIN" "$PORT" "$WORK/data" > "$WORK/kontor.log" 2>&1) & PIDS="$!"
elif [ -f "$KONTOR_DIR/kontor.aiml" ]; then
  (cd "$KONTOR_DIR" && KONTOR_ADMIN_TOKEN="$TOKEN" AIML_MEM_V3=1 exec "$AIML_BIN" kontor.aiml -- "$PORT" "$WORK/data" > "$WORK/kontor.log" 2>&1) & PIDS="$!"
else
  echo "SKIP: no kontor (KONTOR_BIN or KONTOR_DIR)"; exit 0
fi
for _ in $(seq 150); do curl -s -o /dev/null "http://127.0.0.1:$PORT/api/health" && break; sleep 0.2; done
URL="http://127.0.0.1:$PORT"
unset UFO_REGISTRY_TOKEN

echo "ufo venv push / deploy over HTTP"
V="$WORK/build/venv"; mkdir -p "$V/bin" "$V/lib/aiml"
printf "export AIML_VENV='%s'\n" "$V" > "$V/env"
printf '#!/bin/sh\necho v1\n' > "$V/bin/app"; chmod 755 "$V/bin/app"
printf 'lib\n' > "$V/lib/libz.so.1"
printf '{"tools": {\n  "app": {"source": "path:/x", "commit": "", "version": "1", "files": ["bin/app"]}\n}}\n' > "$V/lib/aiml/aiml.installed.json"
D1=$(KONTOR_TOKEN="$TOKEN" "$UFO" venv push "$V" app:v1 --registry "$URL" 2> "$WORK/push.err")
check "push with KONTOR_TOKEN prints a digest" "$(echo "$D1" | grep -cE '^sha256:[0-9a-f]{64}$')" "1"
check "kontor has the tag" "$(curl -s "$URL/v2/app/tags/list" | python3 -c 'import json,sys; print(json.load(sys.stdin)["tags"])')" "['v1']"
T="$WORK/srv/venv"
OUT=$("$UFO" venv deploy app:v1 "$T" --registry "$URL" 2>/dev/null)
check "deploy without a token (anonymous read)" "$OUT" "deployed app:v1 ($D1) to $T"
check "the program runs" "$("$T/bin/app")" "v1"
check "status names the registry" "$("$UFO" venv status "$T" | grep '^registry ')" "registry $URL"
KONTOR_TOKEN=wrong-token "$UFO" venv push "$V" app:x --registry "$URL" > "$WORK/bad.out" 2> "$WORK/bad.err"
check "wrong token: exit 1, no digest" "$? $(cat "$WORK/bad.out")" "1 "
check "no token in any output" "$(cat "$WORK/push.err" "$WORK/bad.err" "$WORK/bad.out" | grep -c -e "$TOKEN" -e wrong-token)" "0"

if command -v "$AIML_BIN" > /dev/null 2>&1; then
  echo "an image from aiml venv … publish --oci, deployed by ufo"
  AV="$WORK/build/aimlvenv"
  "$AIML_BIN" venv "$AV" > /dev/null 2>&1
  KONTOR_TOKEN="$TOKEN" "$AIML_BIN" venv "$AV" publish --oci --kontor "$URL" --repo aimlvenv --tag t1 > "$WORK/publish.log" 2>&1
  check "aiml publish --oci exit 0" "$?" "0"
  AT="$WORK/srv/aiml"
  "$UFO" venv deploy aimlvenv:t1 "$AT" --registry "$URL" > /dev/null 2> "$WORK/deploy.err"
  check "ufo venv deploy of it exit 0" "$?" "0"
  check "same compiler bytes" "$(cmp -s "$AV/bin/aiml" "$AT/bin/aiml" && cmp -s "$AV/lib/libaiml.so" "$AT/lib/libaiml.so" && echo same)" "same"
  check "same file list" "$(cd "$AT" && find . -type f ! -name .ufo-deployed | sort | md5sum)" "$(cd "$AV" && find . -type f | sort | md5sum)"
  check "env names the new place" "$(sh -c ". '$AT/env'; echo \$AIML_VENV")" "$AT"
fi

echo "$PASSES passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
