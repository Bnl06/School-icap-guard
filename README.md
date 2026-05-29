# School ICAP Guard

> **ICAP content filter voor schoolnetwerken.**
> Draait als Squid/OPNsense ICAP-service (REQMOD + RESPMOD), koppelt NetBird-gebruikers automatisch aan per-groep policies, scant met ClamAV, handhaaft DLP-regels en blokkeert URL-categorieën uit de UT-1 blacklist — zonder externe Python-dependencies.

---

## Features

| Feature | Details |
|---|---|
| **ICAP REQMOD + RESPMOD** | Drop-in voor Squid / OPNsense |
| **Per-groep policies** | `student`, `teacher`, `common`, plus elke NetBird-groep |
| **User identity** | NetBird peer-IP → automatisch gesync'd via NetBird API |
| **ClamAV antivirus** | TCP of Unix-socket verbinding met clamd |
| **DLP-regels** | Regex + validators op request- en response-bodies |
| **Weighted phrase lists (Beta)** | E2Guardian-stijl scoring per contentcategorie |
| **URL-blacklists** | UT-1 (70+ categorieën), lokaal gecached |
| **Dashboard** | Web UI op `127.0.0.1:8088` voor live config-beheer |
| **Hot-reload** | User-mapping herladen zonder actieve verbindingen te verbreken |
| **Geen dependencies** | Alleen Python 3.9+ standaardbibliotheek |

---

## Inhoudsopgave

1. [Architectuur](#architectuur)
2. [Benodigdheden](#benodigdheden)
3. [Repository-indeling](#repository-indeling)
4. [Stap 1 — Servicegebruiker aanmaken](#stap-1--servicegebruiker-aanmaken)
5. [Stap 2 — ICAP-service installeren](#stap-2--icap-service-installeren)
6. [Stap 3 — NetBird Service Key aanmaken](#stap-3--netbird-service-key-aanmaken)
7. [Stap 4 — NetBird-sync installeren](#stap-4--netbird-sync-installeren)
8. [Stap 5 — OPNsense / Squid koppelen](#stap-5--opnsense--squid-koppelen)
9. [Variabelenreferentie](#variabelenreferentie)
10. [config.json referentie](#configjson-referentie)
11. [Controle na deployment](#controle-na-deployment)
12. [Updates uitvoeren](#updates-uitvoeren)
13. [Hot-reload vs volledige herstart](#hot-reload-vs-volledige-herstart)
14. [Rechten herstellen](#rechten-herstellen)
15. [Uninstall](#uninstall)
16. [Troubleshooting](#troubleshooting)
17. [Security checklist](#security-checklist)

---

## Architectuur

```
NetBird Dashboard / API
        │  NETBIRD_TOKEN + NETBIRD_API
        ▼
sync_netbird_users.py  (systemd timer, elke 60 s)
        │  schrijft users.json + optioneel policies in config.json
        ▼
/etc/school-icap-guard/
        │
        ▼
School ICAP Guard  ←── ICAP ──→  Squid / OPNsense
(port 13440)                      icap_send_client_ip on
        │
        ├── ClamAV (port 3310 of Unix socket)
        ├── DLP-regels
        ├── UT-1 URL-blacklist
        └── Dashboard  http://127.0.0.1:8088
```

De sync leest `/api/users`, `/api/peers` en `/api/groups` van NetBird en schrijft
`users.json` met een mapping van NetBird-IP → gebruiker → groepen.
Squid moet het client-IP meesturen (`icap_send_client_ip on`) zodat de ICAP-service
de juiste policy kan toepassen.

---

## Benodigdheden

| Vereiste | Toelichting |
|---|---|
| Linux met systemd (Debian 11 / Ubuntu 22.04+) | systemd vereist voor timer en service |
| Python 3.9 of nieuwer | Geen pip-pakketten nodig |
| ClamAV + clamd | `apt install clamav-daemon clamav-freshclam` |
| Squid via OPNsense of standalone | ICAP-ondersteuning + SSL bump voor HTTPS DLP |
| NetBird (cloud of self-hosted) | Voor user/groep-sync |
| Root/sudo op de ICAP-server | Installer en systemd-units vereisen root |

Installeer basispakketten:

```bash
sudo apt update
sudo apt install -y python3 curl jq iproute2 ca-certificates openssl

# Aanbevolen — malware scanning:
sudo apt install -y clamav-daemon clamav-freshclam
sudo systemctl enable --now clamav-daemon
```

Gebruik je geen ClamAV, zet dan in `config.json`:

```json
{ "clamav": { "enabled": false } }
```

---

## Repository-indeling

```
school-icap-guard/
├── README.md
├── school_icap_guard.py              # De ICAP-service — single file, geen deps
├── fix_permissions.sh                # Zet eigenaarschap en modus correct
└── netbird_pkg/
    ├── install.sh                    # Installer voor NetBird-sync (systemd timer + service)
    ├── uninstall.sh                  # Verwijdert de sync timer en service
    ├── sync_netbird_users.py         # Sync-script — door de timer aangeroepen
    └── opnsense_custom_options.conf  # ICAP-stanza voor OPNsense (kant-en-klaar plakken)
```

---

## Stap 1 — Servicegebruiker aanmaken

```bash
sudo useradd \
  --system \
  --shell /usr/sbin/nologin \
  --home /opt/school-icap-guard \
  schoolicap

sudo mkdir -p /opt/school-icap-guard /etc/school-icap-guard
sudo chown -R schoolicap:schoolicap /opt/school-icap-guard /etc/school-icap-guard
```

---

## Stap 2 — ICAP-service installeren

### 2a — Repository clonen en bestand installeren

Verbind via SSH met de server en voer daar alle verdere commando's uit:

```bash
ssh user@<server>
```

Clone de repository op de server:

```bash
git clone https://github.com/Bnl06/School-icap-guard.git /tmp/school-icap-guard
cd /tmp/school-icap-guard
```

Installeer het ICAP-bestand:

```bash
sudo install -o schoolicap -g schoolicap -m 0755 \
  school_icap_guard.py \
  /opt/school-icap-guard/school_icap_guard.py

# Syntax controleren:
python3 -m py_compile /opt/school-icap-guard/school_icap_guard.py && echo "OK"
```

### 2b — systemd service aanmaken

```bash
sudo tee /etc/systemd/system/school-icap-guard.service > /dev/null <<'EOF'
[Unit]
Description=School ICAP Guard
After=network-online.target clamav-daemon.service
Wants=network-online.target clamav-daemon.service

[Service]
Type=simple
User=schoolicap
Group=schoolicap
WorkingDirectory=/opt/school-icap-guard
Environment=PYTHONUNBUFFERED=1
ExecStart=/usr/bin/python3 /opt/school-icap-guard/school_icap_guard.py \
  --config-dir /etc/school-icap-guard
Restart=always
RestartSec=5
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable --now school-icap-guard
sudo systemctl status school-icap-guard --no-pager
```

### 2c — Dashboard-token instellen

Bij de eerste start wordt `config.json` automatisch aangemaakt met een willekeurig
`dashboard_token`. Lees het token uit en bewaar het veilig:

```bash
sudo -u schoolicap jq -r '.server.dashboard_token' /etc/school-icap-guard/config.json
```

Wil je een nieuw token genereren:

```bash
sudo python3 - <<'PY'
import json, pathlib, secrets
path = pathlib.Path('/etc/school-icap-guard/config.json')
data = json.loads(path.read_text())
data.setdefault('server', {})['dashboard_token'] = secrets.token_urlsafe(32)
path.write_text(json.dumps(data, indent=2, ensure_ascii=False) + '\n')
print('Nieuw dashboard_token ingesteld.')
PY
sudo chown schoolicap:schoolicap /etc/school-icap-guard/config.json
sudo chmod 640 /etc/school-icap-guard/config.json
sudo systemctl restart school-icap-guard
```

> **Dashboard** luistert op `127.0.0.1:8088` en is alleen lokaal bereikbaar.
> Bereik het via een SSH-tunnel: `ssh -L 8088:127.0.0.1:8088 user@<server>`.
> Stel het nooit bloot aan het netwerk zonder TLS en firewallregel.

---

## Stap 3 — NetBird Service Key aanmaken

De sync gebruikt een **Service User token** (Personal Access Token) — **geen setup key**.
De token heeft alleen leesrechten op `/api/users`, `/api/peers` en `/api/groups`.

| Token-type | Waarvoor | Gebruikt door dit project |
|---|---|---|
| **Service User PAT** | API-toegang users/peers/groups | ✅ Ja — dit is `NETBIRD_TOKEN` |
| **Setup key** | Nieuwe peers automatisch verbinden | ❌ Niet voor de sync |

### NetBird Cloud

1. Log in op **[https://app.netbird.io](https://app.netbird.io)**.
2. Ga naar **Team → Service Users → Create Service User**.
3. Naam: `school-icap-sync` — Rol: zo laag mogelijk (minimaal leesrechten op users/peers/groups).
4. Open de aangemaakte gebruiker → **Tokens → Create Token**.
5. Naam: `school-icap-sync-token` — stel een vervaldatum in (bijv. 365 dagen).
6. Kopieer de token direct. Hij wordt **één keer getoond**.

API base URL:
```
https://api.netbird.io
```

### Self-hosted NetBird

Dezelfde stappen als hierboven, maar log in op jouw eigen dashboard.

API base URL — gebruik de root URL van je management server, **zonder** `/api` of trailing slash:
```
https://netbird.yourdomain.example
```

Bij sommige advanced installaties op een aparte poort:
```
https://netbird.yourdomain.example:33073
```

### Token verifiëren vóór deployment

```bash
export NETBIRD_API="https://api.netbird.io"          # of je self-hosted URL
export NETBIRD_TOKEN="nbp_YOURTOKEN"

curl -fsS "${NETBIRD_API}/api/users"  -H "Authorization: Token ${NETBIRD_TOKEN}" | jq '.[0] // .'
curl -fsS "${NETBIRD_API}/api/peers"  -H "Authorization: Token ${NETBIRD_TOKEN}" | jq '.[0] // .'
curl -fsS "${NETBIRD_API}/api/groups" -H "Authorization: Token ${NETBIRD_TOKEN}" | jq '.[0] // .'
```

Alle drie calls moeten JSON teruggeven. `401` = token fout of verlopen.
`403` = te weinig rechten op de service user.

---

## Stap 4 — NetBird-sync installeren

De installer:
- Kopieert `sync_netbird_users.py` naar `/opt/school-icap-guard/`
- Schrijft de env-file naar `/etc/school-icap-guard-netbird.env` (modus `640`, eigenaar `root:schoolicap`)
- Maakt een systemd timer aan die elke 60 seconden de sync uitvoert
- Voert direct de eerste sync uit

### 4a — Ga naar de gekloonde repository

Als je de stappen hierboven hebt gevolgd staat de repo al op de server:

```bash
cd /tmp/school-icap-guard
```

### 4b — Voer de installer uit

Token en API-URL inline meegeven zodat ze niet in je shellgeschiedenis terechtkomen:

```bash
# NetBird Cloud:
sudo NETBIRD_API="https://api.netbird.io" \
     NETBIRD_TOKEN="nbp_YOURTOKEN" \
     bash netbird_pkg/install.sh

# Self-hosted NetBird:
sudo NETBIRD_API="https://netbird.yourdomain.example" \
     NETBIRD_TOKEN="nbp_YOURTOKEN" \
     bash netbird_pkg/install.sh
```

Zie [Variabelenreferentie](#variabelenreferentie) voor alle beschikbare opties.

### 4c — Controleer de installatie

```bash
# Timer actief?
sudo systemctl status netbird-users-sync.timer --no-pager

# Eerste sync geslaagd?
sudo journalctl -u netbird-users-sync.service -n 50 --no-pager

# Hoeveel users gesynchroniseerd?
sudo -u schoolicap jq '.ip_map | length' /etc/school-icap-guard/users.json

# Aanwezige policies?
sudo -u schoolicap jq '.policies | keys' /etc/school-icap-guard/config.json
```

### Policies en NetBird-groepen

NetBird-groepsnamen worden genormaliseerd naar lowercase policy keys:

| NetBird-groep | ICAP policy key |
|---|---|
| `Students` | `students` |
| `Leerjaar 1` | `leerjaar_1` |
| `Teachers` | `teachers` |

Met `ICAP_AUTO_CREATE_POLICIES=1` maakt de sync ontbrekende policies automatisch aan
door de policy `ICAP_POLICY_TEMPLATE` (standaard `student`) te kopiëren. Zorg dat
deze templatepolicy bestaat in `config.json` vóórdat je voor het eerst synchroniseert.

---

## Stap 5 — OPNsense / Squid koppelen

### 5a — Bereikbaarheid testen

```bash
nc -vz <ICAP_SERVER_IP> 13440
```

### 5b — ICAP-stanza toevoegen in OPNsense

Ga naar **Services → Web Proxy → Administration → General Settings → Custom Options**
en plak de inhoud van `netbird_pkg/opnsense_custom_options.conf`:

```nginx
icap_enable on
icap_preview_enable on
icap_preview_size 4096
icap_send_client_ip on
icap_send_client_username on

icap_service school_req reqmod_precache bypass=0 icap://<ICAP_SERVER_IP>:13440/reqmod
adaptation_access school_req allow all

icap_service school_resp respmod_precache bypass=0 icap://<ICAP_SERVER_IP>:13440/respmod
adaptation_access school_resp allow all
```

Vervang `<ICAP_SERVER_IP>` door het LAN-IP van de ICAP-server. Klik **Apply**.

### 5c — SSL Inspection (vereist voor HTTPS DLP)

Zonder SSL bump ziet ICAP alleen de CONNECT-tunnel en nooit de versleutelde body.
DLP-regels werken dan niet op HTTPS-verkeer.

In OPNsense: **Services → Web Proxy → Forward Proxy → SSL Inspection**.
Schakel **SSL Inspection** in, importeer je interne CA en distribueer het CA-certificaat
naar clients (via GPO, MDM of handmatig).

### 5d — Header security

Strip identity headers (`X-NetBird-User`, `X-Entra-Groups`, `X-Client-IP`) aan de
rand van je proxy zodat clients ze nooit zelf kunnen injecteren. Voeg ze alleen toe
op een vertrouwde gateway.

---

## Variabelenreferentie

Alle variabelen worden door `install.sh` ingelezen en opgeslagen in
`/etc/school-icap-guard-netbird.env`.

| Variabele | Verplicht | Standaard | Omschrijving |
|---|---|---|---|
| `NETBIRD_TOKEN` | **Ja** | — | Service User PAT. Begint met `nbp_`. **Nooit publiek publiceren of committen.** |
| `NETBIRD_API` | Nee | `https://api.netbird.io` | Base URL van de NetBird API. Geen trailing slash, geen `/api`. |
| `ICAP_CONFIG_DIR` | Nee | `/etc/school-icap-guard` | Map met `users.json` en `config.json`. |
| `ICAP_SERVICE` | Nee | `school-icap-guard.service` | systemd-unit die herstart wordt als hot-reload faalt. |
| `ICAP_AUTO_CREATE_POLICIES` | Nee | `1` | `1` = nieuwe NetBird-groepen krijgen automatisch een policy. |
| `ICAP_POLICY_TEMPLATE` | Nee | `student` | Policy in `config.json` die als template wordt gekopieerd. |
| `SYNC_INTERVAL_SECONDS` | Nee | `60` | Interval van de systemd timer in seconden. |
| `INSTALL_DIR` | Nee | `/opt/school-icap-guard` | Installatiemap voor de Python-scripts. |
| `SYNC_USER` / `SYNC_GROUP` | Nee | `schoolicap` | Linux user/group waarmee de sync draait. |
| `ENV_FILE` | Nee | `/etc/school-icap-guard-netbird.env` | Pad van de env-file. |

---

## config.json referentie

Automatisch aangemaakt bij de eerste start. De belangrijkste sleutels:

```jsonc
{
  "server": {
    "icap_host": "0.0.0.0",         // ICAP bind-adres
    "icap_port": 13440,              // Moet overeenkomen met de OPNsense-stanza
    "dashboard_host": "127.0.0.1",  // Alleen localhost — niet publiek blootstellen
    "dashboard_port": 8088,
    "dashboard_token": "<auto>",    // Behandel als secret — roteer bij twijfel
    "max_body_bytes": 26214400      // 25 MB body-limiet
  },
  "settings": {
    "webfilter_enabled": true,
    "domain_blocking_enabled": true,
    "weighted_phrases_enabled": false,  // Standaard uit — expliciet aanzetten
    "dlp_enabled": true,
    "antivirus_enabled": true,
    "logging_enabled": true,
    "netbird_sync_enabled": true
  },
  "clamav": {
    "enabled": true,
    "host": "127.0.0.1",
    "port": 3310,
    "unix_socket": "",              // Alternatief: "/var/run/clamav/clamd.ctl"
    "timeout_seconds": 30,
    "fail_open": false              // false = blokkeer verkeer als ClamAV niet bereikbaar is
  }
}
```

Bewerk via het dashboard op `http://127.0.0.1:8088` of rechtstreeks in het bestand.
Na directe bestandswijzigingen: `sudo systemctl restart school-icap-guard`.

---

## Controle na deployment

```bash
# 1. Service actief?
sudo systemctl status school-icap-guard --no-pager

# 2. ICAP luistert op poort 13440?
sudo ss -lntp | grep 13440

# 3. Timer actief?
sudo systemctl status netbird-users-sync.timer --no-pager

# 4. Laatste sync geslaagd?
sudo journalctl -u netbird-users-sync.service -n 50 --no-pager

# 5. users.json heeft entries?
sudo -u schoolicap jq '.ip_map | length' /etc/school-icap-guard/users.json

# 6. NetBird API bereikbaar vanaf de server?
set -a; . /etc/school-icap-guard-netbird.env; set +a
curl -fsS "${NETBIRD_API}/api/peers" \
  -H "Authorization: Token ${NETBIRD_TOKEN}" | jq 'length'

# 7. Dashboard reageert?
TOKEN=$(sudo -u schoolicap jq -r '.server.dashboard_token' /etc/school-icap-guard/config.json)
curl -sf -H "Authorization: Bearer $TOKEN" http://127.0.0.1:8088/api/status | jq .
```

---

## Updates uitvoeren

Trek eerst de laatste wijzigingen op de server binnen:

```bash
cd /tmp/school-icap-guard
git pull
```

### Alleen ICAP-service updaten

```bash
sudo install -o schoolicap -g schoolicap -m 0755 \
  school_icap_guard.py \
  /opt/school-icap-guard/school_icap_guard.py

python3 -m py_compile /opt/school-icap-guard/school_icap_guard.py && echo "OK"
sudo systemctl restart school-icap-guard
sudo systemctl status school-icap-guard --no-pager
```

### Alleen NetBird-sync updaten

```bash
sudo install -o root -g root -m 0755 \
  netbird_pkg/sync_netbird_users.py \
  /opt/school-icap-guard/sync_netbird_users.py

sudo systemctl start netbird-users-sync.service
sudo journalctl -u netbird-users-sync.service -n 50 --no-pager
```

---

## Hot-reload vs volledige herstart

| Situatie | Actie |
|---|---|
| Nieuwe NetBird users/peers/groepen | Automatisch — timer roept `POST /api/reload/users` aan elke 60 s |
| Handmatige user-reload (zero downtime) | Zie commando hieronder |
| `config.json` gewijzigd (policies, DLP, drempelwaarden) | `sudo systemctl restart school-icap-guard` |

**Handmatige hot-reload** — herlaadt alleen de user-mapping, geen verbindingen verbroken:

```bash
TOKEN=$(sudo -u schoolicap jq -r '.server.dashboard_token' /etc/school-icap-guard/config.json)
curl -sf -X POST http://127.0.0.1:8088/api/reload/users \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d '{}'
```

---

## Rechten herstellen

Na handmatige bestandsbewerkingen:

```bash
sudo bash fix_permissions.sh
```

Of handmatig:

```bash
sudo chown -R schoolicap:schoolicap /opt/school-icap-guard /etc/school-icap-guard
sudo find /opt/school-icap-guard -type d -exec chmod 750 {} \;
sudo find /opt/school-icap-guard -type f -exec chmod 640 {} \;
sudo chmod 0755 /opt/school-icap-guard/school_icap_guard.py
sudo chmod 0755 /opt/school-icap-guard/sync_netbird_users.py
sudo chown root:schoolicap /etc/school-icap-guard-netbird.env
sudo chmod 640 /etc/school-icap-guard-netbird.env
```

---

## Uninstall

### Alleen NetBird-sync verwijderen

```bash
sudo bash netbird_pkg/uninstall.sh
```

Niet automatisch verwijderd (blijft bewaard voor herinstallatie):
- `/etc/school-icap-guard-netbird.env`
- `/opt/school-icap-guard/sync_netbird_users.py`

Volledig verwijderen:

```bash
sudo bash netbird_pkg/uninstall.sh
sudo rm -f /etc/school-icap-guard-netbird.env
sudo rm -f /opt/school-icap-guard/sync_netbird_users.py
sudo rm -f /usr/local/bin/icap-users-reload.sh
```

### ICAP-service verwijderen

```bash
sudo systemctl disable --now school-icap-guard
sudo rm -f /etc/systemd/system/school-icap-guard.service
sudo systemctl daemon-reload
```

Verwijder data alleen als je zeker weet dat je de configuratie niet meer nodig hebt:

```bash
sudo rm -rf /opt/school-icap-guard
sudo rm -rf /etc/school-icap-guard
sudo rm -f /etc/school-icap-guard-netbird.env
```

---

## Troubleshooting

### Service start niet

```bash
sudo journalctl -u school-icap-guard -n 100 --no-pager
```

Mogelijke oorzaken:
- **Syntax error in config.json** — `python3 -c "import json; json.load(open('/etc/school-icap-guard/config.json'))"`
- **Poort 13440 al in gebruik** — `sudo ss -lntp | grep 13440`
- **Verkeerde bestandsrechten** — `sudo bash fix_permissions.sh`

---

### NetBird-sync geeft `401 Unauthorized`

- `NETBIRD_TOKEN` is fout, verlopen of ingetrokken.
- Je gebruikt een setup key in plaats van een service user PAT.
- De header moet `Authorization: Token <token>` zijn, niet `Bearer`.

```bash
set -a; . /etc/school-icap-guard-netbird.env; set +a
curl -v "${NETBIRD_API}/api/users" \
  -H "Authorization: Token ${NETBIRD_TOKEN}"
```

Token vervangen:

```bash
sudo sed -i 's|^NETBIRD_TOKEN=.*|NETBIRD_TOKEN=nbp_NIEUWTOKEN|' \
  /etc/school-icap-guard-netbird.env
sudo systemctl start netbird-users-sync.service
```

---

### NetBird-sync geeft `403 Forbidden`

De service user heeft te weinig rechten.

1. Verhoog tijdelijk de rol van de service user in het NetBird-dashboard.
2. Test de drie endpoints opnieuw.
3. Beperk de rol daarna terug naar het minimum.

---

### NetBird-sync kan self-hosted URL niet bereiken

```bash
curl -vk "${NETBIRD_API}/api/peers" \
  -H "Authorization: Token ${NETBIRD_TOKEN}"
```

Let op:
- `NETBIRD_API` mag **niet** eindigen op `/api`.
- Sommige advanced installaties vereisen poort `33073`.
- Controleer firewall, reverse proxy en TLS-certificaten.

---

### `users.json` blijft leeg na sync

Mogelijke oorzaken:
- NetBird peers zijn verbonden via setup key, niet via user-login — zij hebben geen `user_id`.
- De service user ziet niet alle peers/users.

```bash
sudo journalctl -u netbird-users-sync.service -n 100 --no-pager | grep -E "WARN|ERROR|skip"
sudo -u schoolicap jq '.meta' /etc/school-icap-guard/users.json
```

---

### DLP blokkeert niet op HTTPS

Zonder SSL bump ziet ICAP alleen de CONNECT-tunnel, nooit de versleutelde body.
Schakel SSL Inspection in via OPNsense (**Services → Web Proxy → Forward Proxy → SSL Inspection**)
en distribueer het CA-certificaat naar clients.

---

## Snelle installatie-samenvatting

Alle commando's worden **op de server** uitgevoerd (SSH of directe toegang).

```bash
# 1. Basispakketten
sudo apt update
sudo apt install -y python3 curl jq git iproute2 ca-certificates clamav-daemon clamav-freshclam
sudo systemctl enable --now clamav-daemon

# 2. Servicegebruiker en directories
sudo useradd --system --shell /usr/sbin/nologin --home /opt/school-icap-guard schoolicap
sudo mkdir -p /opt/school-icap-guard /etc/school-icap-guard
sudo chown -R schoolicap:schoolicap /opt/school-icap-guard /etc/school-icap-guard

# 3. Repository clonen
git clone https://github.com/Bnl06/School-icap-guard.git /tmp/school-icap-guard
cd /tmp/school-icap-guard

# 4. ICAP-service installeren
sudo install -o schoolicap -g schoolicap -m 0755 \
  school_icap_guard.py /opt/school-icap-guard/school_icap_guard.py

# 5. systemd service aanmaken (zie Stap 2b voor de volledige unit)
# ... tee /etc/systemd/system/school-icap-guard.service ...
sudo systemctl daemon-reload
sudo systemctl enable --now school-icap-guard

# 6. NetBird-sync installeren
sudo NETBIRD_API="https://api.netbird.io" \
     NETBIRD_TOKEN="nbp_YOURTOKEN" \
     bash netbird_pkg/install.sh

# 7. Controles
sudo systemctl status school-icap-guard --no-pager
sudo systemctl status netbird-users-sync.timer --no-pager
sudo journalctl -u netbird-users-sync.service -n 50 --no-pager
sudo -u schoolicap jq '.ip_map | length' /etc/school-icap-guard/users.json
```
