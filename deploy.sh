#!/usr/bin/env bash
# deploy.sh – richtet die Voting App auf den drei Servern ein
# Reihenfolge: data-server -> worker-server -> web-server (über den Jump Host)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

KEY="$SCRIPT_DIR/votingapp.pem"
KNOWN_HOSTS="$SCRIPT_DIR/.known_hosts"
VPC_CIDR="10.0.0.0/16"   # muss zu aws_vpc.main in terraform/network.tf passen

# --- Adressen aus terraform output ----------------------------------------
tf_out() { terraform -chdir=terraform output -raw "$1"; }

WEB_IP="$(tf_out web_public_ip)"
WORKER_IP="$(tf_out worker_private_ip)"
DATA_IP="$(tf_out data_private_ip)"

# --- SSH-Helfer -------------------------------------------------------------
SSH_OPTS=(
  -i "$KEY"
  -o IdentitiesOnly=yes
  -o UserKnownHostsFile="$KNOWN_HOSTS"
  -o StrictHostKeyChecking=accept-new
  -o ServerAliveInterval=15
  -o ServerAliveCountMax=4
)

# direkt auf den web-server
ssh_web() {
  ssh "${SSH_OPTS[@]}" "ubuntu@$WEB_IP" "$@"
}

# auf einen privaten Server, über den web-server als Jump Host
ssh_private() {
  local host="$1"; shift
  ssh "${SSH_OPTS[@]}" \
    -o ProxyCommand="ssh ${SSH_OPTS[*]} -W %h:%p ubuntu@$WEB_IP" \
    "ubuntu@$host" "$@"
}

# ===========================================================================
# 1. data-server: Redis und PostgreSQL konfigurieren
# ===========================================================================
echo "==> data-server ($DATA_IP)"

ssh_private "$DATA_IP" "sudo bash -s -- '$VPC_CIDR' '$DATA_IP'" <<'REMOTE'
set -euo pipefail
VPC_CIDR="$1"
DATA_IP="$2"
export DEBIAN_FRONTEND=noninteractive

# Warten, bis die User Data durch ist
cloud-init status --wait || true

# Bis zu 5 Minuten warten, bis der Paketspiegel über das NAT Gateway erreichbar ist
wait_net() {
  local mirror
  mirror="$(awk '/^URIs:/ {print $2; exit}' /etc/apt/sources.list.d/ubuntu.sources 2>/dev/null)"
  mirror="${mirror:-http://archive.ubuntu.com/ubuntu/}"
  echo -n "warte auf Internet ($mirror) "
  for _ in $(seq 1 60); do
    if curl -fs -m 5 -o /dev/null "$mirror"; then
      echo "ok"
      return 0
    fi
    echo -n "."
    sleep 5
  done
  echo
  echo "FEHLER: Paketspiegel nach 5 Minuten nicht erreichbar (NAT Gateway?)" >&2
  return 1
}

# Fallback, falls apt beim ersten Boot fehlgeschlagen ist
if ! dpkg -s redis-server postgresql >/dev/null 2>&1; then
  wait_net
  apt-get update
  apt-get install -y redis-server postgresql
fi

# Zeile ersetzen, wenn es sie gibt – sonst am Ende anhängen
# set_line <datei> <regex für den Zeilenanfang> <neue zeile>
set_line() {
  local file="$1" regex="$2" line="$3"
  if grep -qE "$regex" "$file"; then
    sed -i -E "s|$regex.*|$line|" "$file"
  else
    echo "$line" >> "$file"
  fi
}

# bis zu 30 Sekunden warten, bis ein Befehl klappt
wait_for() {
  for _ in $(seq 1 30); do
    "$@" && return 0
    sleep 1
  done
  echo "FEHLER: Timeout bei: $*" >&2
  return 1
}

# --- Redis ---
set_line /etc/redis/redis.conf '^bind '           'bind 0.0.0.0 ::1'
set_line /etc/redis/redis.conf '^protected-mode ' 'protected-mode no'

# --- PostgreSQL (Versionsnummer im Pfad automatisch ermitteln) ---
PG_DIR="$(ls -d /etc/postgresql/*/main | head -n 1)"

set_line "$PG_DIR/postgresql.conf" '^#?listen_addresses' "listen_addresses = '*'"

HBA_LINE="host all all ${VPC_CIDR} scram-sha-256"
grep -qxF "$HBA_LINE" "$PG_DIR/pg_hba.conf" || echo "$HBA_LINE" >> "$PG_DIR/pg_hba.conf"

systemctl restart redis-server
systemctl restart postgresql

# Passwort für den User postgres (nicht in Miguels Liste, aber nötig:
# die Apps melden sich mit postgres/postgres an)
wait_for pg_isready -q
sudo -u postgres psql -v ON_ERROR_STOP=1 -c "ALTER USER postgres PASSWORD 'postgres';"

# --- Health Check: über die private IP, also so, wie die Apps verbinden ---
redis_ok() { [ "$(redis-cli -h "$DATA_IP" ping 2>/dev/null)" = "PONG" ]; }
pg_ok()    { PGPASSWORD=postgres psql -h "$DATA_IP" -U postgres -d postgres -tAc 'SELECT 1' >/dev/null 2>&1; }

wait_for redis_ok
wait_for pg_ok
echo "data-server OK"
REMOTE

# ===========================================================================
# 2. worker-server
# ===========================================================================
echo "==> worker-server ($WORKER_IP)"

# Quellcode hochladen (bin/ und obj/ von lokalen Builds weglassen)
tar -C worker --exclude=bin --exclude=obj -cz . \
  | ssh_private "$WORKER_IP" "sudo rm -rf /tmp/worker-src && sudo mkdir -p /tmp/worker-src && sudo tar -xz -C /tmp/worker-src"

# Unit-Datei mit eingesetzter IP hochladen
sed "s/__DATA_IP__/${DATA_IP}/g" systemd/worker.service \
  | ssh_private "$WORKER_IP" "sudo tee /etc/systemd/system/worker.service > /dev/null"

ssh_private "$WORKER_IP" "sudo bash -s" <<'REMOTE'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
export DOTNET_CLI_TELEMETRY_OPTOUT=1
export DOTNET_NOLOGO=1

cloud-init status --wait || true

# Bis zu 5 Minuten warten, bis der Paketspiegel über das NAT Gateway erreichbar ist
wait_net() {
  local mirror
  mirror="$(awk '/^URIs:/ {print $2; exit}' /etc/apt/sources.list.d/ubuntu.sources 2>/dev/null)"
  mirror="${mirror:-http://archive.ubuntu.com/ubuntu/}"
  echo -n "warte auf Internet ($mirror) "
  for _ in $(seq 1 60); do
    if curl -fs -m 5 -o /dev/null "$mirror"; then
      echo "ok"
      return 0
    fi
    echo -n "."
    sleep 5
  done
  echo
  echo "FEHLER: Paketspiegel nach 5 Minuten nicht erreichbar (NAT Gateway?)" >&2
  return 1
}

# .NET 10 SDK aus den Ubuntu-Paketquellen
if ! dpkg -s dotnet-sdk-10.0 >/dev/null 2>&1; then
  wait_net
  apt-get update
  apt-get install -y dotnet-sdk-10.0
fi

# eigener User ohne Login
id -u worker >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin worker

# bauen und nach /opt/worker veröffentlichen
dotnet publish /tmp/worker-src/Worker.csproj -c Release -o /opt/worker

systemctl daemon-reload
systemctl enable worker
systemctl restart worker

# Health Check: läuft der Dienst nach 10 Sekunden noch?
sleep 10
if ! systemctl is-active --quiet worker; then
  echo "FEHLER: worker läuft nicht" >&2
  journalctl -u worker -n 30 --no-pager >&2
  exit 1
fi
journalctl -u worker -n 5 --no-pager
echo "worker-server OK"
REMOTE

# ===========================================================================
# 3. web-server
# ===========================================================================
echo "==> web-server ($WEB_IP)"

# Quellcode hochladen (lokale venv / node_modules / Caches weglassen)
tar -C vote --exclude=venv --exclude=.venv --exclude=__pycache__ -cz . \
  | ssh_web "sudo mkdir -p /opt/vote && sudo tar -xz -C /opt/vote"

tar -C result --exclude=node_modules -cz . \
  | ssh_web "sudo mkdir -p /opt/result && sudo tar -xz -C /opt/result"

# Unit-Dateien mit eingesetzter IP hochladen
sed "s/__DATA_IP__/${DATA_IP}/g" systemd/vote.service \
  | ssh_web "sudo tee /etc/systemd/system/vote.service > /dev/null"

sed "s/__DATA_IP__/${DATA_IP}/g" systemd/result.service \
  | ssh_web "sudo tee /etc/systemd/system/result.service > /dev/null"

ssh_web "sudo bash -s" <<'REMOTE'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

cloud-init status --wait || true

# bis zu 30 Sekunden warten, bis ein Befehl klappt
wait_for() {
  for _ in $(seq 1 30); do
    "$@" && return 0
    sleep 1
  done
  echo "FEHLER: Timeout bei: $*" >&2
  return 1
}

# Pakete: Python-venv für vote, Node.js für result
if ! dpkg -s python3-venv nodejs npm >/dev/null 2>&1; then
  apt-get update
  apt-get install -y python3-venv nodejs npm
fi

# eigene User ohne Login
id -u vote   >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin vote
id -u result >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin result

# --- vote: virtuelle Umgebung + Abhängigkeiten (gunicorn steht in requirements.txt) ---
[ -x /opt/vote/venv/bin/python ] || python3 -m venv /opt/vote/venv
/opt/vote/venv/bin/pip install --upgrade pip
/opt/vote/venv/bin/pip install -r /opt/vote/requirements.txt

# --- result: Node-Abhängigkeiten ---
cd /opt/result
npm install --omit=dev

# --- Dienste starten ---
systemctl daemon-reload
systemctl enable vote result
systemctl restart vote result

# Health Check auf dem Server
web_ok()    { curl -fsS -o /dev/null http://localhost:80; }
result_ok() { curl -fsS -o /dev/null http://localhost:8080; }

if ! wait_for web_ok; then
  journalctl -u vote -n 30 --no-pager >&2
  exit 1
fi
if ! wait_for result_ok; then
  journalctl -u result -n 30 --no-pager >&2
  exit 1
fi
echo "web-server OK (lokal)"
REMOTE

# Health Check von außen: prüft Dienste UND Security Group
for port in 80 8080; do
  ok=0
  for _ in $(seq 1 15); do
    if curl -fsS -o /dev/null --max-time 5 "http://${WEB_IP}:${port}"; then
      ok=1; break
    fi
    sleep 2
  done
  if [ "$ok" -ne 1 ]; then
    echo "FEHLER: http://${WEB_IP}:${port} von außen nicht erreichbar" >&2
    exit 1
  fi
done

echo
echo "Deployment fertig."
echo "  vote:   http://${WEB_IP}"
echo "  result: http://${WEB_IP}:8080"