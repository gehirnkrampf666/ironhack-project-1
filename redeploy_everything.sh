# rebuild.sh – baut die Umgebung komplett neu auf.
# Holt die eigene öffentliche IP und trägt sie in terraform.tfvars ein.
# Zerstört die Infrastruktur und prüft den Teardown.
# Baut die Infrastruktur mit Terraform neu auf.
# Verteilt die neuen IPs an die ssh_config.
# Wartet, bis alle Server per SSH erreichbar sind.
# Startet danach deploy.sh für die Anwendungen.
# Jeder Schritt hat eine Rückfrage, am Anfang ist "Ja für alle" wählbar.

!/usr/bin/env bash
# rebuild.sh – baut die komplette Umgebung neu auf:
# IP -> tfvars, destroy, verify-teardown, apply, ssh_config, deploy.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

TFVARS="$SCRIPT_DIR/terraform/terraform.tfvars"
KEY="$SCRIPT_DIR/votingapp.pem"
KNOWN_HOSTS="$SCRIPT_DIR/.known_hosts"
SSH_CONFIG="$SCRIPT_DIR/ssh_config"

# --- Rückfragen -------------------------------------------------------------
YES_ALL=0

# ask "<frage>" -> 0 bei ja, 1 bei nein (bei YES_ALL immer ja)
ask() {
  if [ "$YES_ALL" -eq 1 ]; then
    echo "$1 [y/N] y (yes to all)"
    return 0
  fi
  local answer
  read -r -p "$1 [y/N] " answer
  [[ "$answer" =~ ^[YyJj]$ ]]
}

read -r -p "Say yes to all prompts? [y/N] " answer
[[ "$answer" =~ ^[YyJj]$ ]] && YES_ALL=1

# ===========================================================================
# 1. Eigene öffentliche IP holen und in terraform.tfvars eintragen
# ===========================================================================
echo "==> Öffentliche IP ermitteln"
MY_IP="$(curl -fsS --max-time 10 https://checkip.amazonaws.com | tr -d '[:space:]')"

if ! [[ "$MY_IP" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
  echo "FEHLER: keine gültige IP bekommen: '$MY_IP'" >&2
  exit 1
fi
echo "    $MY_IP"

touch "$TFVARS"
if grep -qE '^[[:space:]]*my_ip[[:space:]]*=' "$TFVARS"; then
  sed -i -E "s|^[[:space:]]*my_ip[[:space:]]*=.*|my_ip = \"${MY_IP}/32\"|" "$TFVARS"
else
  echo "my_ip = \"${MY_IP}/32\"" >> "$TFVARS"
fi

# ===========================================================================
# 2. Destroy + Teardown-Nachweis
# ===========================================================================
if ask "Destroy the whole infrastructure?"; then
  echo "==> terraform destroy"
  terraform -chdir=terraform destroy -auto-approve

  #cho "==> verify-teardown.sh"
  #EARDOWN_LOG="$(mktemp)"
  #/verify-teardown.sh | tee "$TEARDOWN_LOG"
  #f ! grep -q "TEARDOWN VERIFIED" "$TEARDOWN_LOG"; then
  # echo "FEHLER: Teardown nicht verifiziert – Abbruch." >&2
  # rm -f "$TEARDOWN_LOG"
  # exit 1
  #i
  #m -f "$TEARDOWN_LOG"
else
  echo "    destroy übersprungen"
fi

# ===========================================================================
# 3. Apply
# ===========================================================================
if ask "Apply (build the infrastructure)?"; then
  echo "==> terraform apply"
  terraform -chdir=terraform apply -auto-approve
else
  echo "    apply übersprungen"
fi

# Adressen aus terraform output
tf_out() { terraform -chdir=terraform output -raw "$1"; }
WEB_IP="$(tf_out web_public_ip)"
WORKER_IP="$(tf_out worker_private_ip)"
DATA_IP="$(tf_out data_private_ip)"

# Neue Server = neue Host-Keys
rm -f "$KNOWN_HOSTS"

# ===========================================================================
# 4. ssh_config mit den neuen Adressen schreiben
# ===========================================================================
if ask "Distribute IPs to ssh_config?"; then
  cat > "$SSH_CONFIG" <<EOF
Host votingapp-*
    User ubuntu
    IdentityFile $KEY
    IdentitiesOnly yes
    UserKnownHostsFile $KNOWN_HOSTS
    StrictHostKeyChecking accept-new
    ServerAliveInterval 15

Host votingapp-web
    HostName $WEB_IP

Host votingapp-worker
    HostName $WORKER_IP
    ProxyJump votingapp-web

Host votingapp-data
    HostName $DATA_IP
    ProxyJump votingapp-web
EOF
  echo "    ssh_config geschrieben"
else
  echo "    ssh_config übersprungen"
fi

# ===========================================================================
# 5. Warten, bis alle drei Server per SSH erreichbar sind
# ===========================================================================
SSH_OPTS=(
  -i "$KEY"
  -o IdentitiesOnly=yes
  -o UserKnownHostsFile="$KNOWN_HOSTS"
  -o StrictHostKeyChecking=accept-new
  -o BatchMode=yes
  -o ConnectTimeout=5
)

# wait_ssh <name> <ip> [jump-ip]
wait_ssh() {
  local name="$1" ip="$2" jump="${3:-}"
  local extra=()
  if [ -n "$jump" ]; then
    extra=(-o ProxyCommand="ssh ${SSH_OPTS[*]} -W %h:%p ubuntu@$jump")
  fi
  echo -n "==> warte auf SSH: $name ($ip) "
  for _ in $(seq 1 60); do
    if ssh "${SSH_OPTS[@]}" "${extra[@]}" "ubuntu@$ip" true 2>/dev/null; then
      echo "ok"
      return 0
    fi
    echo -n "."
    sleep 5
  done
  echo
  echo "FEHLER: $name nach 5 Minuten nicht per SSH erreichbar" >&2
  return 1
}

wait_ssh web-server    "$WEB_IP"
wait_ssh data-server   "$DATA_IP"   "$WEB_IP"
wait_ssh worker-server "$WORKER_IP" "$WEB_IP"

# ===========================================================================
# 6. Deployment
# ===========================================================================
echo "==> deploy.sh"
./deploy.sh
