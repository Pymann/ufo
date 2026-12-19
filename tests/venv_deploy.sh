#!/bin/bash
# ufo venv push / deploy / status (doc/venv.md §5) — against a --root registry,
# no network, no root.
#   UFO=./ufo tests/venv_deploy.sh
#   UFO=./ufo AIML=<aiml> tests/venv_deploy.sh     → also a venv made by `aiml venv`
set -u
cd "$(dirname "$0")/.."
UFO="$(readlink -f "${UFO:-./ufo}")"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
FAILS=0; PASSES=0
pass() { PASSES=$((PASSES + 1)); echo "  ok   $1"; }
fail() { FAILS=$((FAILS + 1)); echo "  FAIL $1"; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: got '$2' want '$3'"; fi; }
REG="$WORK/registry"
# the layer digests of <repo>:<tag> in the --root registry, comma-separated
layers() { python3 -c '
import json,sys
d=sys.argv[1]; idx=json.load(open(d+"/index.json"))
m=idx["manifests"][0]["digest"].split(":")[1]
man=json.load(open(d+"/blobs/sha256/"+m))
print(",".join(l["digest"] for l in man["layers"]))' "$REG/$1/$2"; }
# the paths of one layer (0-based) of <repo>:<tag>
layer_files() { python3 -c '
import json,sys,tarfile
d=sys.argv[1]; idx=json.load(open(d+"/index.json"))
m=idx["manifests"][0]["digest"].split(":")[1]
man=json.load(open(d+"/blobs/sha256/"+m))
h=man["layers"][int(sys.argv[2])]["digest"].split(":")[1]
print(",".join(sorted(t.name for t in tarfile.open(d+"/blobs/sha256/"+h) if not t.isdir())))' "$REG/$1/$2" "$3"; }
leftovers() { (cd "$(dirname "$1")" && ls -d "$(basename "$1")".new.* "$(basename "$1")".old.* 2>/dev/null | wc -l); }

# A fake venv: the layout of aiml spec/68, small files, one real ELF.
make_venv() {
  local v="$1"
  mkdir -p "$v/bin" "$v/lib/aiml/9rooms" "$v/share/9rooms/client"
  printf "export AIML_VENV='%s'\nexport AIML='%s/bin/aiml'\nexport PATH='%s/bin'\"\${PATH:+:\$PATH}\"\n" "$v" "$v" "$v" > "$v/env"
  cp /bin/true "$v/bin/aiml"
  printf 'runtime\n' > "$v/lib/libaiml.so"
  printf 'ssl\n' > "$v/lib/libssl.so.3"; ln -s libssl.so.3 "$v/lib/libssl.so"
  printf '#!/bin/sh\necho game v1\n' > "$v/bin/game"; chmod 755 "$v/bin/game"
  printf 'client v1\n' > "$v/share/9rooms/client/client.js"
  printf 'pkg\n' > "$v/lib/aiml/9rooms/mod.aiml"
  printf '{"packages": {}}\n' > "$v/lib/aiml/aiml.packages.json"
  printf '{"tools": {\n  "9rooms": {"source": "path:/src", "commit": "", "version": "1", "files": ["bin/game", "share/9rooms/client/client.js", "lib/aiml/9rooms"]}\n}}\n' > "$v/lib/aiml/aiml.installed.json"
}

echo "push"
V="$WORK/build/venv"; make_venv "$V"
mkdir -p "$WORK/notvenv/bin"
"$UFO" venv push "$WORK/notvenv" app:x --root "$REG" > /dev/null 2>&1
check "refuses a directory without env" "$?" "1"
check "refused push sent nothing" "$([ -e "$REG/app/x" ] && echo there || echo none)" "none"
D1="$("$UFO" venv push "$V" app:v1 --root "$REG" 2>/dev/null)"
check "push v1 exit 0, prints the digest" "${D1:0:7}" "sha256:"
check "three layers" "$(layers app v1 | tr ',' '\n' | wc -l)" "3"
check "layer libs" "$(layer_files app v1 0)" "lib/libssl.so,lib/libssl.so.3"
check "layer aiml" "$(layer_files app v1 1)" "bin/aiml,env,lib/libaiml.so"
check "layer project" "$(layer_files app v1 2)" "bin/game,lib/aiml/9rooms/mod.aiml,lib/aiml/aiml.installed.json,lib/aiml/aiml.packages.json,lib/aiml/ufo.venv,share/9rooms/client/client.js"
check "the venv itself is unchanged" "$([ -e "$V/lib/aiml/ufo.venv" ] && echo changed || echo same)" "same"
check "no staging left beside the venv" "$(ls -d "$V".ufo-push.* 2>/dev/null | wc -l)" "0"
D1B="$("$UFO" venv push "$V" app:v1b --root "$REG" 2>/dev/null)"
check "the same venv again gives the same digest" "$D1B" "$D1"
touch -d '2001-01-01' "$V/bin/game"
check "an mtime change alone changes nothing" "$("$UFO" venv push "$V" app:v1c --root "$REG" 2>/dev/null)" "$D1"
GLIBC="$(cd "$WORK" && mkdir -p g && cd g && python3 - "$REG/app/v1" <<'EOF'
import json,sys,tarfile
d=sys.argv[1]; idx=json.load(open(d+"/index.json"))
man=json.load(open(d+"/blobs/sha256/"+idx["manifests"][0]["digest"].split(":")[1]))
t=tarfile.open(d+"/blobs/sha256/"+man["layers"][2]["digest"].split(":")[1])
print(t.extractfile("lib/aiml/ufo.venv").read().decode().strip())
EOF
)"
check "ufo.venv names the glibc /bin/true needs" "$(echo "$GLIBC" | grep -cE '^glibc 2\.[0-9]+(\.[0-9]+)?$')" "1"
printf 'KONTOR_TOKEN=geheim\n' > "$V/kontor.env"; cp "$V/kontor.env" "$V/kontor.env~"
mkdir -p "$V/__exodus_cache/apt" "$V/__aiml_cache"; printf 'x\n' > "$V/__exodus_cache/apt/a"; printf 'x\n' > "$V/__aiml_cache/b"
check "kontor.env and the caches stay here: still the same digest" "$("$UFO" venv push "$V" app:v1d --root "$REG" 2>/dev/null)" "$D1"
mkdir -p "$V/share/x"; printf 'example\n' > "$V/share/x/kontor.env"
"$UFO" venv push "$V" app:deep --root "$REG" > /dev/null 2>&1
check "only at the root of the venv" "$(layer_files app deep 1 | tr ',' '\n' | grep kontor)" "share/x/kontor.env"
rm -rf "$V/share/x"

# v2: a new program, the client changed, an old file gone
printf '#!/bin/sh\necho media v2\n' > "$V/bin/media"; chmod 755 "$V/bin/media"
printf 'client v2\n' > "$V/share/9rooms/client/client.js"
printf '{"tools": {\n  "9rooms": {"source": "path:/src", "commit": "", "version": "2", "files": ["bin/game", "bin/media", "share/9rooms/client/client.js", "lib/aiml/9rooms"]}\n}}\n' > "$V/lib/aiml/aiml.installed.json"
"$UFO" venv push "$V" app:v2 --root "$REG" > /dev/null 2>&1
check "push v2 exit 0" "$?" "0"
check "v2 shares libs and aiml with v1" "$(layers app v2 | cut -d, -f1,2)" "$(layers app v1 | cut -d, -f1,2)"
check "v2 has another project layer" "$([ "$(layers app v2 | cut -d, -f3)" != "$(layers app v1 | cut -d, -f3)" ] && echo differs)" "differs"

echo "deploy"
T="$WORK/srv/9rooms/venv"; mkdir -p "$WORK/srv/9rooms/logs"; printf 'keep\n' > "$WORK/srv/9rooms/prod.env"
OUT="$("$UFO" venv deploy app:v1 "$T" --root "$REG" 2>/dev/null)"
check "deploy v1 exit 0" "$?" "0"
check "deploy says what it did" "$OUT" "deployed app:v1 ($D1) to $T"
check "game is there and runs" "$("$T/bin/game")" "game v1"
check "files byte-identical" "$(cmp -s "$V/bin/aiml" "$T/bin/aiml" && cmp -s "$V/lib/libssl.so.3" "$T/lib/libssl.so.3" && echo same)" "same"
check "symlink kept" "$(readlink "$T/lib/libssl.so")" "libssl.so.3"
check "env names the new place" "$(sh -c ". '$T/env'; echo \$AIML_VENV")" "$T"
check "env no longer names the build path" "$(grep -c "$V" "$T/env")" "0"
check "status: reference" "$("$UFO" venv status "$T" | grep '^reference ')" "reference app:v1"
check "status: digest" "$("$UFO" venv status "$T" | grep '^digest ')" "digest $D1"
check "status: registry root" "$("$UFO" venv status "$T" | grep -c '^root ')" "1"
check "nothing left beside it" "$(leftovers "$T")" "0"
check "data beside the venv untouched" "$(cat "$WORK/srv/9rooms/prod.env")" "keep"

check "no kontor.env came with the image" "$([ -e "$T/kontor.env" ] && echo there || echo none)" "none"
printf 'KONTOR_TOKEN=server\n' > "$T/kontor.env"; chmod 600 "$T/kontor.env"
"$UFO" venv deploy app:v2 "$T" --root "$REG" > /dev/null 2>&1
check "deploy v2 exit 0" "$?" "0"
check "the server's kontor.env stays, mode too" "$(cat "$T/kontor.env") $(stat -c %a "$T/kontor.env")" "KONTOR_TOKEN=server 600"
check "v2: the new program is there" "$("$T/bin/media")" "media v2"
check "v2: the client changed" "$(cat "$T/share/9rooms/client/client.js")" "client v2"
check "status names v2" "$("$UFO" venv status "$T" | grep '^reference ')" "reference app:v2"

"$UFO" venv deploy app:v1 "$T" --root "$REG" > /dev/null 2>&1
check "rollback to v1 exit 0" "$?" "0"
check "rollback: the program only v2 had is gone" "$([ -e "$T/bin/media" ] && echo there || echo gone)" "gone"
check "rollback: the client is v1 again" "$(cat "$T/share/9rooms/client/client.js")" "client v1"
check "nothing left beside it after three deploys" "$(leftovers "$T")" "0"

"$UFO" venv deploy app:v2 "$T" --root "$REG" --keep-old > /dev/null 2>&1
check "--keep-old keeps the previous venv" "$(ls -d "$T".old.* 2>/dev/null | wc -l)" "1"
check "--keep-old: the kept one is v1" "$(cat "$T".old.*/share/9rooms/client/client.js 2>/dev/null)" "client v1"
rm -rf "$T".old.*

echo "refusals"
mkdir -p "$WORK/plain"; printf 'mine\n' > "$WORK/plain/file"
"$UFO" venv deploy app:v1 "$WORK/plain" --root "$REG" > /dev/null 2>&1
check "refuses a directory that is not a venv" "$?" "1"
check "that directory is untouched" "$(ls "$WORK/plain")" "file"
check "no new dir left beside it" "$(leftovers "$WORK/plain")" "0"

"$UFO" venv deploy app:nope "$T" --root "$REG" > /dev/null 2>&1
check "unknown tag: exit 1" "$?" "1"
check "unknown tag: the venv still v2" "$("$UFO" venv status "$T" | grep '^reference ')" "reference app:v2"
check "unknown tag: nothing left beside it" "$(leftovers "$T")" "0"

# an image whose ELF needs a glibc no server has
printf '\177ELF fake GLIBC_2.99\0' > "$V/bin/future"; chmod 755 "$V/bin/future"
"$UFO" venv push "$V" app:future --root "$REG" > /dev/null 2>&1
"$UFO" venv deploy app:future "$T" --root "$REG" > /dev/null 2>&1
check "glibc 2.99 needed: exit 1" "$?" "1"
check "glibc refused: the venv still v2" "$("$UFO" venv status "$T" | grep '^reference ')" "reference app:v2"
check "glibc refused: nothing left beside it" "$(leftovers "$T")" "0"
rm -f "$V/bin/future"

"$UFO" venv status "$WORK/plain" > /dev/null 2>&1
check "status of a never-deployed dir: exit 1" "$?" "1"
"$UFO" venv deploy > /dev/null 2>&1
check "deploy without arguments: exit 1" "$?" "1"

if [ -n "${AIML:-}" ] && [ -x "$AIML" ]; then
  echo "a venv made by aiml venv"
  AV="$WORK/build/aimlvenv"
  "$AIML" venv "$AV" > /dev/null 2>&1
  "$UFO" venv push "$AV" aiml:t --root "$REG" > /dev/null 2>&1
  check "push exit 0" "$?" "0"
  AT="$WORK/srv/aiml/venv"
  "$UFO" venv deploy aiml:t "$AT" --root "$REG" > /dev/null 2>&1
  check "deploy exit 0" "$?" "0"
  check "same compiler bytes" "$(cmp -s "$AV/bin/aiml" "$AT/bin/aiml" && echo same)" "same"
  check "env names the new place" "$(sh -c ". '$AT/env'; echo \$AIML")" "$AT/bin/aiml"
  # as well as the one it came from (a venv made from a venv may need the system's
  # libraries, the same on both sides: see .github/ci/setup-aiml.sh)
  check "the compiler runs as it did before" "$("$AT/bin/aiml" --version 2>&1 | sed "s|$AT|V|g")" "$("$AV/bin/aiml" --version 2>&1 | sed "s|$AV|V|g")"
fi

echo "$PASSES passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
