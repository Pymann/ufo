# ufo venv — an aiml venv to a server and back

Status: **implemented 2026-12-15** in `lib/venvcli.aiml` — tests/venv_deploy.sh 53/53,
tests/venv_kontor.sh 12/12 (live kontor, and an image from `aiml venv … publish --oci`).

An aiml venv (aiml spec/68) is a self-contained directory: `bin/`, `lib/`, `env`,
movable because every binary finds its libraries through `RUNPATH $ORIGIN/../lib`.
That makes it the unit of a deploy: the CI builds the venv, `ufo venv push` puts it
into kontor as an OCI image, and on the server `ufo venv deploy` puts exactly that
image in place.  A rollback is a `deploy` of an older tag.  No symlinks, no rsync, no
GitHub Actions artifacts.

```
ufo venv push   <venv> <repo>:<tag> (--registry <url> | --root <dir>)
ufo venv deploy <repo>:<tag> <dir>  (--registry <url> | --root <dir>) [--keep-old]
ufo venv status <dir>
```

`--registry` talks to an OCI registry (kontor's `/v2/`, `ufo.kit.KontorKit`),
`--root` to a directory of layouts (`ufo.kit.LayoutKit`, for tests and offline use),
both as in `ufo image` (doc/kit.md).

**Token (V-1).**  `UFO_REGISTRY_TOKEN`, else `KONTOR_TOKEN` (the name aiml and the
CI already use), as a Bearer token.  Never on the command line, never logged.  No
token = anonymous.  kontor's own CA: `AIML_WSS_CA` (the aiml HTTP client reads it).
`push` needs the right `write` in the repository, `deploy` only `read`.

How cosmos is deployed with it, step by step: [tech-sheet-cosmos-deploy.md](tech-sheet-cosmos-deploy.md).

## 1. `ufo venv push <venv> <repo>:<tag>`

- **V-10** `<venv>` must be a venv: it has a file `env` and a directory `bin/`.
  Otherwise exit 1, nothing is sent.
- **V-11** **Three layers, lowest first**, so that a deploy usually changes only the
  last one:

  | layer | holds | changes with |
  |---|---|---|
  | `libs` | the files and symlinks directly in `lib/` named `lib*.so*`, except aiml's own `libaiml*` | an apt pin, a new library |
  | `aiml` | everything not in the other two: `bin/aiml`, `lib/libaiml.so`, `lib/wasm32/`, `lib/aiml-builtin/`, `env`, … | a new aiml |
  | `project` | every path listed under `files` in `lib/aiml/aiml.installed.json` (aiml F68-56) except those in `libs`, the tables `lib/aiml/aiml.installed.json`, `lib/aiml/aiml.packages.json`, `lib/aiml/aiml.assets.json`, `assets/`, and `lib/aiml/ufo.venv` (V-13) | every commit |

  A listed path that is a directory takes its whole subtree.  A layer that would be
  empty is left out.  The venv itself is not changed: the layers are staged with hard
  links in a sibling directory `<venv>.ufo-push.<random>` (copies where hard links
  fail), which is removed afterwards.
- **V-12** **Reproducible.**  Every entry gets the mtime `$SOURCE_DATE_EPOCH`, else 0
  (as aiml F68-151).  The same files give the same digests on every runner, so the
  registry is not sent a blob it has (`HEAD` first, doc/kit.md §3): when only the
  project changed, only the `project` layer, config and manifest go up.
- **V-13** **What the venv needs from the server.**  `push` scans every ELF file of the
  venv for the versions `GLIBC_2.<n>[.<m>]` it references and writes the highest into
  `lib/aiml/ufo.venv` in the `project` layer:

  ```
  glibc 2.38
  ```

  No ELF file references glibc → no `glibc` line.
- **V-15** **What stays on the machine.**  `push` leaves out, at the root of the venv:
  every file whose name contains `kontor.env` — it holds the kontor token (aiml
  F68-182) — and the caches `__exodus_cache/` and `__aiml_cache/` (aiml F68-2).
- **V-14** Output: the manifest digest (`sha256:…`) on stdout, exit 0.  Any error →
  message on stderr, exit 1.

## 2. `ufo venv deploy <repo>:<tag> <dir>`

`<dir>` is where the venv lives on the server, e.g. `~/9rooms/venv`.  Data, logs,
`prod.env`, `tls/` live **beside** it and are never touched.

- **V-20** `<dir>` must be absent or a venv (a file `env` in it).  Anything else
  (a file, a directory without `env`) → exit 1, nothing changed.  `deploy` never
  replaces a directory that is not a venv.
- **V-21** **One deploy at a time.**  `deploy` holds an exclusive lock on
  `<dir>.ufo-lock` (`flock`) for its whole run; a second one waits.
- **V-22** **Into a fresh directory.**  The image is pulled (blobs already in the work
  directory are not fetched again) and imported into a new, empty sibling
  `<dir>.new.<random>` — never on top of the old venv.  So the result is exactly the
  image: a file that only the old version had is gone — but for `kontor.env` (V-29).
- **V-23** **glibc check.**  If the image's `lib/aiml/ufo.venv` names `glibc X`, the
  server's glibc (the highest `GLIBC_2.<n>` version that its `libc.so.6` defines)
  must be at least `X`.  Lower → exit 1, the new directory is removed, the old venv
  stays.  No `libc.so.6` found → a warning, the deploy goes on.
- **V-24** **`env` for the new place.**  The image's `env` names the path the venv was
  built at.  `deploy` replaces it with the absolute path of `<dir>`, so
  `. <dir>/env` works on the server (aiml F68-14 does the same).
- **V-25** **Record.**  `deploy` writes `<new>/.ufo-deployed`:

  ```
  reference 9rooms:3f2a9c1
  digest sha256:…
  registry https://kontor.example.org      (or: root <dir>)
  deployed 2026-12-15 06:40                 (UTC)
  ```

- **V-26** **Swap.**  `<dir>` → `<dir>.old.<random>`, then `<dir>.new.<random>` → `<dir>`
  (two `rename`s in the same directory, so the venv is never half-written: before the
  swap `<dir>` is entirely the old version, after it entirely the new one).  If the
  second rename fails, the first is undone.  Then the old directory is removed,
  unless `--keep-old`.  Running processes keep the files they have open; the new
  version runs after the services are restarted (not ufo's job).
- **V-27** **Any failure before the swap** leaves `<dir>` as it was and removes the new
  directory.
- **V-29** **`kontor.env` belongs to the server.**  If the venv that is replaced has
  one, the new venv gets it, with the same mode.  One that an image brings along
  (pushed by an older ufo) is not taken.
- **V-28** Output: `deployed <repo>:<tag> (sha256:…) to <dir>`, exit 0.

## 3. `ufo venv status <dir>`

- **V-30** Prints `<dir>/.ufo-deployed` as it is, exit 0.  No such file (never
  deployed, or not a venv) → message, exit 1.

## 4. Rollback

```
ufo venv deploy 9rooms:<older tag> ~/9rooms/venv --registry https://kontor…
systemctl --user restart 9rooms-game 9rooms-media 9rooms-static
```

The same command; V-22 guarantees that nothing of the newer version remains.  How
many tags stay available is kontor's retention (`repo: oci`, `keep_last`).

## 5. Tests — `tests/venv_deploy.sh`

Against a `--root` registry, no network, no root.  A fake venv is built from
small files plus one real ELF (`/bin/true`) so that V-13 has something to scan.

| check | spec |
|---|---|
| push refuses a directory that is not a venv | V-10 |
| push gives three layers; the second push of the same venv gives the same digest | V-11, V-12 |
| a push after changing only a project file changes only the last layer | V-11, V-12 |
| `lib/aiml/ufo.venv` names a glibc version | V-13 |
| `kontor.env`, a copy of it and the caches are in no layer; a `kontor.env` deeper down is | V-15 |
| deploy keeps the server's `kontor.env` and its mode, and takes none from an image | V-29 |
| deploy into an absent `<dir>` gives the venv, byte-identical files, executable bits kept | V-22 |
| `env` names `<dir>`, not the build path | V-24 |
| `status` shows reference and digest | V-25, V-30 |
| deploy v2 over v1: the file only v1 had is gone, the new one is there | V-22 |
| rollback to v1: the file only v2 had is gone | §4 |
| no `<dir>.new.*` / `<dir>.old.*` left behind; `--keep-old` keeps one | V-26 |
| deploy refuses a `<dir>` that is not a venv, and leaves it untouched | V-20 |
| deploy of an image that needs `glibc 2.99` fails, old venv untouched | V-23, V-27 |
| deploy of a tag that does not exist fails, old venv untouched | V-27 |
| status of a never-deployed directory exits 1 | V-30 |
| a venv made by `aiml venv` (with `AIML` set) goes up and comes back runnable | V-11, V-22 |

`tests/venv_kontor.sh` does it over HTTP against a live kontor: push with
`KONTOR_TOKEN`, deploy with anonymous read, a wrong token refused without the
token in any output, and an image written by `aiml venv … publish --oci` deployed
by `ufo venv deploy` with the same bytes.
