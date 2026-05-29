#!/usr/bin/env bash
set -euo pipefail

INSTALL_DIR="${INSTALL_DIR:-/opt/school-icap-guard}"
CONFIG_DIR="${CONFIG_DIR:-/etc/school-icap-guard}"
ENV_FILE="${ENV_FILE:-/etc/school-icap-guard-netbird.env}"
RELOAD_SCRIPT="/usr/local/bin/icap-users-reload.sh"
USER="schoolicap"
GROUP="schoolicap"

if [[ "${EUID}" -ne 0 ]]; then
  echo "ERROR: run als root: sudo bash fix_permissions.sh"
  exit 1
fi

echo "==> Rechten zetten voor School ICAP Guard"
echo "    INSTALL_DIR : $INSTALL_DIR"
echo "    CONFIG_DIR  : $CONFIG_DIR"
echo "    USER        : $USER"
echo ""

# --- /opt/school-icap-guard ---
if [[ -d "$INSTALL_DIR" ]]; then
  chown -R "$USER:$GROUP" "$INSTALL_DIR"
  find "$INSTALL_DIR" -type d -exec chmod 750 {} \;
  find "$INSTALL_DIR" -type f -exec chmod 640 {} \;
  # Python scripts uitvoerbaar
  [[ -f "$INSTALL_DIR/school_icap_guard.py" ]]  && chmod 0755 "$INSTALL_DIR/school_icap_guard.py"
  [[ -f "$INSTALL_DIR/sync_netbird_users.py" ]] && chmod 0755 "$INSTALL_DIR/sync_netbird_users.py"
  echo "OK: $INSTALL_DIR"
else
  echo "SKIP: $INSTALL_DIR bestaat niet"
fi

# --- /etc/school-icap-guard ---
if [[ -d "$CONFIG_DIR" ]]; then
  chown -R "$USER:$GROUP" "$CONFIG_DIR"
  find "$CONFIG_DIR" -type d -exec chmod 750 {} \;
  find "$CONFIG_DIR" -type f -exec chmod 640 {} \;
  echo "OK: $CONFIG_DIR"
else
  echo "SKIP: $CONFIG_DIR bestaat niet"
fi

# --- env-file ---
if [[ -f "$ENV_FILE" ]]; then
  chown root:"$GROUP" "$ENV_FILE"
  chmod 640 "$ENV_FILE"
  echo "OK: $ENV_FILE"
else
  echo "SKIP: $ENV_FILE bestaat niet"
fi

# --- reload script ---
if [[ -f "$RELOAD_SCRIPT" ]]; then
  chown root:root "$RELOAD_SCRIPT"
  chmod 0755 "$RELOAD_SCRIPT"
  echo "OK: $RELOAD_SCRIPT"
else
  echo "SKIP: $RELOAD_SCRIPT bestaat niet"
fi

echo ""
echo "==> Verificatie"
echo ""
echo "--- $INSTALL_DIR ---"
ls -la "$INSTALL_DIR" 2>/dev/null || echo "(leeg of niet aanwezig)"

echo ""
echo "--- $CONFIG_DIR ---"
ls -la "$CONFIG_DIR" 2>/dev/null || echo "(leeg of niet aanwezig)"

echo ""
echo "--- $ENV_FILE ---"
ls -la "$ENV_FILE" 2>/dev/null || echo "(niet aanwezig)"

echo ""
echo "KLAAR."
