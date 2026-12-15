# Tech Sheet: cosmos deployen mit `ufo venv`

Stand: 15.12.2026 · ufo `main` ab `1d50a92` (`ufo venv`) · aiml v2.0.0.23 · cosmos `main` ab `93e61b0` (doc/spec/112 §112.11)

## Prinzip

Die CI von cosmos baut cosmos in ein aiml-venv und lädt es als Image nach kontor. Auf dem kontor-Server holt der Betreiber genau diese Version nach `/opt/cosmos` und startet die Dienste neu. Ein Rollback ist derselbe Befehl mit einem älteren Commit.

```
CI (cosmos):  install cosmos ins venv → Abnahme → ufo venv push → kontor
Server:       sudo deploy/server/install.sh --image cosmos:<commit> --registry …
              (darin: ufo venv deploy cosmos:<commit> /opt/cosmos, Dienste neu starten)
```

`/opt/cosmos` ist dann selbst das venv mit `bin/`, `lib/` und `env`. Die Units bleiben unverändert, weil sie schon `/opt/cosmos/bin/…` aufrufen. Alles andere bleibt, wo es ist, und wird von keinem Deploy angefasst: `/etc/cosmos*`, `/var/lib/cosmos*`, `/usr/local/libexec/cosmos/`, `cosmosctl`, die Units und das AppArmor-Profil.

## Die drei Befehle

| Befehl | Wo | Was er tut |
| --- | --- | --- |
| `ufo venv push <venv> cosmos:<commit> --registry <url>` | CI | lädt das venv als drei Schichten nach kontor (Bibliotheken, aiml, cosmos). Was kontor schon hat, wird nicht noch einmal übertragen. Gibt den Digest aus. |
| `ufo venv deploy cosmos:<commit> /opt/cosmos --registry <url>` | Server | lädt die Version in ein neues Verzeichnis neben `/opt/cosmos`, prüft die glibc und tauscht dann. Bei einem Fehler bleibt die alte Version unverändert. |
| `ufo venv status /opt/cosmos` | Server | zeigt, welche Version installiert ist: Name, Commit, Digest und Zeitpunkt. |

Der Token kommt aus `UFO_REGISTRY_TOKEN` (sonst `KONTOR_TOKEN`) und nie von der Kommandozeile; `install.sh` liest ihn aus der Datei `--registry-token-file`. Das CA-Zertifikat von kontor steht in `AIML_WSS_CA` (`install.sh`: `--kontor-ca`).

## 0. Was cosmos dafür mitbringt (umgesetzt)

- `agent` ist im Paket: `aiml.tool.json` baut `exodus-agent.json` und legt `bin/agent` ab.
- `bwrap` liegt in `/opt/cosmos-sandbox/bwrap`, nicht mehr in `/opt/cosmos/bin`. `cosmos-agent.service`, das AppArmor-Profil `cosmos-server` und der Isolationstest nennen diesen Pfad.
- `install.sh` baut nichts mehr. Schritt 3 ruft `ufo venv deploy <image> /opt/cosmos`. Ein `/opt/cosmos` in der alten Form (ohne `env`) löst es einmal ab. Scheitert der Deploy, bleibt alles, wie es war, und kein Dienst wird angehalten.
- Die Abnahme (`deploy/server/test_install.sh`, CI-Job `server-setup`) spielt das auf einem frischen Ubuntu 24.04 durch: alte Form ablösen, Image, das es nicht gibt, Update auf ein zweites Image.

## 1. Einmalig: kontor

1. Token mit Schreibrecht auf das OCI-Repo `cosmos` für die CI anlegen und als Secret `KONTOR_PUSH_TOKEN` in Pymann/cosmos hinterlegen. `KONTOR_URL` und `KONTOR_CA` gibt es dort schon (§112.6). Ohne dieses Secret lädt die CI nichts hoch und bleibt trotzdem grün.
2. Auf dem Server reicht ein Token mit Leserecht, als Datei (z. B. `~/kontor-read.token`).
3. Aufbewahrung in kontor: `repo: oci`, Treffer `cosmos`, `keep_last: 10`. So bleiben die letzten 10 Versionen für Rollbacks.

## 2. Einmalig: Server

Wie bisher nach `deploy/server/GUIDE.md` (Checkout von cosmos, nur für `deploy/server/`). Gebaut wird auf dem Server nichts. Einmal ufo installieren (GUIDE Schritt 2):

```bash
sudo install -d -o "$USER" /opt/ufo
AIML_KONTOR_URL=https://127.0.0.1:8443 AIML_KONTOR_TOKEN="$(cat ~/kontor-read.token)" \
    bash .github/ci/setup-aiml.sh /opt/ufo
sudo chown -R root:root /opt/ufo
```

## 3. CI (Pymann/cosmos, Job `server-setup`)

```yaml
- name: Build cosmos into the venv
  run: aiml venv "$AIML_VENV" install cosmos --path .
- name: Install and accept
  run: bash deploy/server/test_install.sh
- name: Push the venv to kontor          # nur main, nur mit KONTOR_PUSH_TOKEN
  run: ufo venv push "$AIML_VENV" "cosmos:$GITHUB_SHA" --registry "$KONTOR_URL"
```

Hochgeladen wird nur, was die Abnahme bestanden hat. Die CI startet keinen Deploy, weil der Server von GitHub aus nicht erreichbar ist (§112.8). Den Deploy macht der Betreiber.

## 4. Deploy

Auf dem Server, als Betreiber, im Checkout von cosmos:

```bash
sudo deploy/server/install.sh --image cosmos:<commit> \
     --registry https://127.0.0.1:8443 --registry-token-file ~/kontor-read.token
/opt/ufo/bin/ufo venv status /opt/cosmos
```

`install.sh` holt das venv nach `/opt/cosmos`, legt bwrap nach `/opt/cosmos-sandbox`, prüft die Isolation und startet die Dienste neu. Tokens, Pipelines und `/etc/cosmos*` bleiben stehen. Alle Dateien in `/opt/cosmos` gehören root.

## 5. Rollback

Derselbe Befehl mit dem älteren Commit:

```bash
sudo deploy/server/install.sh --image cosmos:<älterer commit> \
     --registry https://127.0.0.1:8443 --registry-token-file ~/kontor-read.token
```

Danach ist von der neueren Version nichts mehr übrig, auch keine Dateien, die nur sie hatte. Daten in `/var/lib/cosmos*` bleiben, wie sie sind. Eine Änderung am KV-Format macht ein Rollback also nicht rückgängig.

## 6. Was installiert ist

```bash
/opt/ufo/bin/ufo venv status /opt/cosmos
# reference cosmos:3f2a9c1…
# digest sha256:…
# registry https://kontor…
# deployed 2026-12-15 06:40
```

Verfügbare Versionen: `curl --cacert … https://kontor…/v2/cosmos/tags/list`.

## 7. Wenn etwas schiefgeht

| Meldung | Bedeutung | Was tun |
| --- | --- | --- |
| `… needs glibc 2.39, this machine has 2.35 — … unchanged` | Der Runner ist neuer als der Server. | Auf einem passenden Runner bauen. Die alte Version läuft weiter. |
| `cannot pull cosmos:<commit> — … unchanged` | Den Tag gibt es nicht, oder kontor ist nicht erreichbar oder der Token fehlt. | Tag mit `tags/list` prüfen, `--kontor-ca` und `--registry-token-file` prüfen. |
| `/opt/cosmos is not a venv — not replaced` | `ufo venv deploy` wurde direkt auf ein `/opt/cosmos` der alten Form gerufen. | Stattdessen `install.sh` nehmen: es löst die alte Form ab. |
| Push: Exit 1 ohne Digest | Der Token hat kein Schreibrecht auf `cosmos`. | Das Secret `KONTOR_PUSH_TOKEN` prüfen. |

Zwei Deploys gleichzeitig warten aufeinander (Sperre `/opt/cosmos.ufo-lock`). Mit `--keep-old` bleibt die vorige Version als `/opt/cosmos.old.<zufall>` liegen, zum Beispiel zum Vergleichen.
