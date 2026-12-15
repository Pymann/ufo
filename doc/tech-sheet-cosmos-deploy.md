# Tech Sheet: cosmos deployen mit `ufo venv`

Stand: 15.12.2026 · ufo `main` ab `1d50a92` (`ufo venv`), aiml mit F68-54a (PR #169, gemergt) · cosmos `main`

## Prinzip

Die CI von cosmos baut cosmos in ein aiml-venv und lädt es als Image nach kontor. Auf dem kontor-Server holt der Betreiber genau diese Version nach `/opt/cosmos` und startet die Dienste neu. Ein Rollback ist derselbe Befehl mit einem älteren Commit.

```
CI (cosmos):  aiml venv → install cosmos → Tests → ufo venv push → kontor
Server:       sudo ufo venv deploy cosmos:<commit> /opt/cosmos  →  Dienste neu starten
```

`/opt/cosmos` ist dann selbst das venv mit `bin/`, `lib/` und `env`. Die Units bleiben unverändert, weil sie schon `/opt/cosmos/bin/…` aufrufen. Alles andere bleibt, wo es ist, und wird von keinem Deploy angefasst: `/etc/cosmos*`, `/var/lib/cosmos*`, `/usr/local/libexec/cosmos/`, `cosmosctl`, die Units und das AppArmor-Profil.

## Die drei Befehle

| Befehl | Wo | Was er tut |
| --- | --- | --- |
| `ufo venv push <venv> cosmos:<commit> --registry <url>` | CI | lädt das venv als drei Schichten nach kontor (Bibliotheken, aiml, cosmos). Was kontor schon hat, wird nicht noch einmal übertragen. Gibt den Digest aus. |
| `ufo venv deploy cosmos:<commit> /opt/cosmos --registry <url>` | Server | lädt die Version in ein neues Verzeichnis neben `/opt/cosmos`, prüft die glibc und tauscht dann. Bei einem Fehler bleibt die alte Version unverändert. |
| `ufo venv status /opt/cosmos` | Server | zeigt, welche Version installiert ist: Name, Commit, Digest und Zeitpunkt. |

Der Token kommt aus `KONTOR_TOKEN` und nie von der Kommandozeile. Das CA-Zertifikat von kontor steht in `AIML_WSS_CA`.

## 0. Was cosmos dafür noch braucht (nicht umgesetzt)

Diese drei Änderungen in cosmos sind Voraussetzung. Ich setze sie erst um, wenn du zustimmst:

1. **`agent` ins venv.** `aiml.tool.json` kennt heute `cosmosd`, `cosmos-api`, `cosmos-svcproxy`, `cosmos-kontor`, `cosmos-rt` und `cosmos-oci`, aber nicht `agent`. Dazu kommen `"exodus-agent.json"` unter `configs` und `"agent"` unter `programs`.
2. **`bwrap` raus aus `/opt/cosmos/bin`.** `install.sh` kopiert heute das System-`bwrap` nach `/opt/cosmos/bin/bwrap`. Ein Deploy ersetzt `/opt/cosmos` vollständig und würde diese Kopie entfernen. Vorschlag: `/opt/cosmos-sandbox/bwrap`, mit angepasstem Pfad in `install.sh`, `cosmos-agent.service` und im AppArmor-Profil `cosmos-server`.
3. **`install.sh` Schritt 3.** Statt Binaries und Ladekette aus dem Checkout zu kopieren, ruft `install.sh` `ufo venv deploy cosmos:<commit> /opt/cosmos` auf. Die übrigen Schritte bleiben: Nutzer, AppArmor, `/etc`, Units, Tokens.

## 1. Einmalig: kontor

1. Token mit Schreibrecht auf das OCI-Repo `cosmos` für die CI anlegen und als Secret `KONTOR_TOKEN` in Pymann/cosmos hinterlegen. `KONTOR_URL` und `KONTOR_CA` gibt es dort schon (§112.6).
2. Auf dem Server reicht Lesen. Erlaubt kontor anonymes Lesen, braucht `deploy` keinen Token.
3. Aufbewahrung in kontor: `repo: oci`, Treffer `cosmos`, `keep_last: 10`. So bleiben die letzten 10 Versionen für Rollbacks.

## 2. Einmalig: Server

Wie bisher nach `deploy/server/GUIDE.md`, mit `install.sh` nach Punkt 0.3. Zusätzlich braucht der Server einmal ufo, aus einem aiml-venv:

```bash
aiml venv /opt/ufo && . /opt/ufo/env
aiml venv /opt/ufo install ufo --git https://github.com/Pymann/ufo
```

## 3. CI (Pymann/cosmos, `.github/workflows/ci.yml`)

```yaml
- name: Build cosmos into a venv
  run: |
    aiml venv out/cosmos
    aiml venv out/cosmos install cosmos --path .

- name: Tests
  run: <wie bisher, gegen die Binaries aus dem Bau oben>

- name: Push to kontor
  if: github.ref == 'refs/heads/main'
  env:
    KONTOR_TOKEN: ${{ secrets.KONTOR_TOKEN }}
    AIML_WSS_CA: ${{ runner.temp }}/kontor-ca.pem   # aus secrets.KONTOR_CA geschrieben
  run: ufo venv push out/cosmos cosmos:${{ github.sha }} --registry ${{ secrets.KONTOR_URL }}
```

`install --path .` baut im Checkout. Die Tests nutzen danach dieselben Binaries, es wird also nichts doppelt gebaut. Die CI startet keinen Deploy, weil der Server von GitHub aus nicht erreichbar ist (§112.8). Den Deploy macht der Betreiber.

## 4. Deploy

Auf dem Server, als Betreiber:

```bash
. /opt/ufo/env
sudo -E ufo venv deploy cosmos:<commit> /opt/cosmos --registry https://kontor…
sudo systemctl restart cosmosd cosmos-api cosmos-agent
ufo venv status /opt/cosmos
```

`sudo` ist nötig, weil `/opt/cosmos` root gehört (§112.2). Alle Dateien im Image gehören `0:0`, als root ausgepackt also wieder root. `cosmos-agent` prüft beim Start mit `ExecStartPre=` die Isolation wie bisher (F112-9).

## 5. Rollback

Derselbe Befehl mit dem älteren Commit:

```bash
sudo -E ufo venv deploy cosmos:<älterer commit> /opt/cosmos --registry https://kontor…
sudo systemctl restart cosmosd cosmos-api cosmos-agent
```

Danach ist von der neueren Version nichts mehr übrig, auch keine Dateien, die nur sie hatte. Daten in `/var/lib/cosmos*` bleiben, wie sie sind. Eine Änderung am KV-Format macht ein Rollback also nicht rückgängig.

## 6. Was installiert ist

```bash
ufo venv status /opt/cosmos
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
| `cannot pull cosmos:<commit> — … unchanged` | Den Tag gibt es nicht, oder kontor ist nicht erreichbar oder der Token fehlt. | Tag mit `tags/list` prüfen, `AIML_WSS_CA` und Token prüfen. |
| `/opt/cosmos is not a venv — not replaced` | `/opt/cosmos` stammt noch aus dem alten `install.sh` (kein `env`). | Einmal das neue `install.sh` laufen lassen (Punkt 0.3). |
| Push: Exit 1 ohne Digest | Der Token hat kein Schreibrecht auf `cosmos`. | Das Secret `KONTOR_TOKEN` prüfen. |

Zwei Deploys gleichzeitig warten aufeinander (Sperre `/opt/cosmos.ufo-lock`). Mit `--keep-old` bleibt die vorige Version als `/opt/cosmos.old.<zufall>` liegen, zum Beispiel zum Vergleichen.
