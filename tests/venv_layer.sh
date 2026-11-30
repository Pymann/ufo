#!/bin/bash
# The aiml venv as a layer (aiml spec/68 §5): a stage creates it in its root, the upper
# directory goes in as a layer, and `ufo layer apply` gives back a venv that works where it
# lands — after `aiml venv` there rewrote its env (F68-14).
#   UFO=./ufo AIML=<build-tree or venv aiml> tests/venv_layer.sh
set -u
cd "$(dirname "$0")/.."
UFO="${UFO:-./ufo}"
AIML="${AIML:-$(command -v aiml)}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
FAILS=0; PASSES=0
pass() { PASSES=$((PASSES + 1)); echo "  ok   $1"; }
fail() { FAILS=$((FAILS + 1)); echo "  FAIL $1"; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: got '$2' want '$3'"; fi; }
[ -x "$AIML" ] || { echo "  FAIL no aiml compiler (set AIML)"; exit 1; }
export GIT_COMMITTER_NAME=cosmos GIT_COMMITTER_EMAIL=cosmos@example.org GIT_COMMITTER_DATE="1700000000 +0000"
R="$WORK/repo"
$UFO init "$R" > /dev/null

echo "the venv stage: aiml venv into the stage's root"
UPPER="$WORK/upper"
"$AIML" venv "$UPPER/opt/aiml" > /dev/null 2>&1
check "venv created" "$([ -f "$UPPER/opt/aiml/env" ] && echo yes)" "yes"
VENV=$($UFO -C "$R" layer commit "$UPPER" --pipeline aiml --stage venv --run 1 2>/dev/null)
check "committed as a layer" "${#VENV}" "40"
# aiml spec/68 F68-94: a runtime with a wasm32/ directory next to it (the release layout,
# a venv made from a venv) brings lib/wasm32/ along -- two more files, and only then.
# aiml spec/68 §10: a newer compiler writes its version pin to lib/aiml.version as well.
WANT="opt/aiml/bin/aiml
opt/aiml/env
opt/aiml/lib/aiml/aiml.packages.json
opt/aiml/lib/libaiml.so"
[ -f "$UPPER/opt/aiml/lib/aiml.version" ] && WANT="$WANT
opt/aiml/lib/aiml.version"
SRC_WASM="$(dirname "$(readlink -f "$AIML")")/../lib/wasm32"
if [ -d "$SRC_WASM" ]; then
  WANT="$WANT
opt/aiml/lib/wasm32/emsdk.version
opt/aiml/lib/wasm32/libaiml_wasm.a"
fi
# aiml spec/68 F68-139: the libraries that come with the compiler (lib/aiml-builtin/, e.g.
# @ui_test) are copied along when the runtime has them -- exactly the files it has.
SRC_BUILTIN="$(dirname "$(readlink -f "$AIML")")/../lib/aiml-builtin"
if [ -d "$SRC_BUILTIN" ]; then
  WANT="$WANT
$(cd "$SRC_BUILTIN/.." && find aiml-builtin -type f | sed 's|^|opt/aiml/lib/|')"
fi
WANT="$(printf '%s\n' "$WANT" | sort | tr '\n' ,)"
check "the layer holds only the venv" "$(git -C "$R" ls-tree --name-only -r "$VENV" | grep -v '^\.ufo-attributes$' | sort | tr '\n' ,)" "$WANT"

echo "checked out elsewhere"
ROOT="$WORK/root"
$UFO -C "$R" layer apply "$ROOT" aiml/venv 2>/dev/null
check "bin/aiml executable" "$([ -x "$ROOT/opt/aiml/bin/aiml" ] && echo yes)" "yes"
check "same compiler bytes" "$(cmp -s "$UPPER/opt/aiml/bin/aiml" "$ROOT/opt/aiml/bin/aiml" && echo same)" "same"
if [ -d "$SRC_WASM" ]; then
  check "the wasm32 runtime travels with it" "$(cmp -s "$UPPER/opt/aiml/lib/wasm32/libaiml_wasm.a" "$ROOT/opt/aiml/lib/wasm32/libaiml_wasm.a" && echo same)" "same"
fi
"$ROOT/opt/aiml/bin/aiml" venv "$ROOT/opt/aiml" > /dev/null 2>&1
check "aiml venv rewrites env for the new place" "$(sh -c ". '$ROOT/opt/aiml/env'; echo \$AIML")" "$ROOT/opt/aiml/bin/aiml"
printf -- '- def:\n    name: main\n    return: i32\n    body:\n      - print: ["hallo aus dem layer"]\n      - return: 0\n' > "$WORK/hallo.aiml"
check "aiml from PATH runs a program" \
  "$(cd "$WORK" && env -i HOME="$WORK" AIML_CACHE="$WORK/cache" sh -c ". '$ROOT/opt/aiml/env'; aiml hallo.aiml" 2>&1)" "hallo aus dem layer"
check "nothing outside the venv was needed" "$(ls "$ROOT")" "opt"

echo "$PASSES passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
