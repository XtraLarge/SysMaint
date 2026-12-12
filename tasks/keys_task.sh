#!/usr/bin/env bash
set -euo pipefail

BASE_DIR=${BASE_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)}
source "$BASE_DIR/lib/common.sh"

DEFAULT_KEY_DIR=$BASE_DIR/keys
if [[ -d /etc/sysmaint/keys ]]; then
  DEFAULT_KEY_DIR=/etc/sysmaint/keys
fi

KEY_DIR=${KEY_DIR:-$DEFAULT_KEY_DIR}
MANAGED_KEY_DIR=${MANAGED_KEY_DIR:-${KEYS_MANAGED_DIR:-$KEY_DIR/managed}}
NEW_KEY_FILE=${NEW_KEY_FILE:-$KEY_DIR/new_user.pub}
OLD_KEY_FILE=${OLD_KEY_FILE:-$KEY_DIR/old_user.pub}
BACKUP_KEY_FILE=${BACKUP_KEY_FILE:-$KEY_DIR/backup.pub}
RESET_KEYS=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --reset)
      RESET_KEYS=1
      shift
      ;;
    *)
      err "Unbekannte Option für keys_task.sh: $1"
      exit 1
      ;;
  esac
done

collect_managed_keys() {
  local file found=0

  if [[ -d $MANAGED_KEY_DIR ]]; then
    for file in "$MANAGED_KEY_DIR"/*.pub; do
      [[ -e $file ]] || continue
      require_file "$file"
      while IFS= read -r line || [[ -n $line ]]; do
        printf '%s\n' "$line"
      done < "$file"
      found=1
    done
  fi

  if (( found == 0 )); then
    require_file "$OLD_KEY_FILE"
    require_file "$NEW_KEY_FILE"
    while IFS= read -r line || [[ -n $line ]]; do
      printf '%s\n' "$line"
    done < "$OLD_KEY_FILE"
    while IFS= read -r line || [[ -n $line ]]; do
      printf '%s\n' "$line"
    done < "$NEW_KEY_FILE"
  fi
}

if [[ ${BK:-0} == "1" ]]; then
  require_file "$BACKUP_KEY_FILE"
fi

desired_keys=$(
  collect_managed_keys
  if [[ ${BK:-0} == "1" ]]; then
    while IFS= read -r line || [[ -n $line ]]; do
      printf '%s\n' "$line"
    done < "$BACKUP_KEY_FILE"
  fi
)

desired_keys=$(printf '%s\n' "$desired_keys" | awk 'NF && !seen[$0]++')
managed_keys=$(printf '%s\n' "$desired_keys" | awk 'NF { if (count++) print ""; print }')

remote_script_template=$(cat <<'EOF_REMOTE'
set -eu
MANAGED_BEGIN="# BEGIN SYSMAINT MANAGED KEYS"
MANAGED_END="# END SYSMAINT MANAGED KEYS"
RESET_KEYS="__RESET_KEYS__"
TMP_MANAGED="$(mktemp)"

cat > "$TMP_MANAGED" <<'EOF_MANAGED_KEYS'
__MANAGED_KEYS__
EOF_MANAGED_KEYS

# Some platforms regenerate /root/.ssh/authorized_keys from their own
# configuration (OPNsense: config.xml, Home Assistant SSH add-on: add-on
# options). A block written into the file is lost on the next regeneration,
# so on those platforms the managed block is kept in the configuration itself.
detect_platform() {
  if [ -f /usr/local/etc/inc/config.inc ] && [ -x /usr/local/bin/php ]; then
    echo opnsense
  elif [ -n "$(ha_token)" ] && command -v curl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    echo ha-addon
  else
    echo file
  fi
}

ha_token() {
  if [ -n "${SUPERVISOR_TOKEN:-}" ]; then
    printf '%s' "$SUPERVISOR_TOKEN"
  elif [ -r /run/s6/container_environment/SUPERVISOR_TOKEN ]; then
    cat /run/s6/container_environment/SUPERVISOR_TOKEN
  fi
}

# $1: current key list (one entry per line) -> new key list on stdout.
# Lines outside the managed block stay as they are. A managed key whose key
# material already appears outside the block is not added a second time.
merge_config_keys() {
  unmanaged="$(mktemp)"
  if [ "$RESET_KEYS" = "1" ]; then
    : > "$unmanaged"
  else
    awk -v begin="$MANAGED_BEGIN" -v end="$MANAGED_END" '
      $0 == begin { skip = 1; next }
      $0 == end { skip = 0; next }
      skip == 0 && NF { print }
    ' "$1" > "$unmanaged"
  fi
  cat "$unmanaged"
  printf '%s\n' "$MANAGED_BEGIN"
  awk -v uf="$unmanaged" '
    function keybody(line,   n, i, f) {
      n = split(line, f, /[ \t]+/)
      for (i = 1; i < n; i++) if (f[i] ~ /^(ssh-|ecdsa-|sk-)/) return f[i + 1]
      return ""
    }
    # Commented-out lines cannot authorize access: ignore them here.
    BEGIN { while ((getline l < uf) > 0) { if (l ~ /^[ \t]*#/) continue; b = keybody(l); if (b != "") have[b] = 1 } }
    NF {
      b = keybody($0)
      if ((b == "" || !(b in have)) && !seen[$0]++) print
    }
  ' "$TMP_MANAGED"
  printf '%s\n' "$MANAGED_END"
  rm -f "$unmanaged"
}

apply_opnsense() {
  php_file="$(mktemp)"
  cur="$(mktemp)"
  new="$(mktemp)"
  cat > "$php_file" <<'EOF_PHP'
<?php
require_once('config.inc');
require_once('auth.inc');
require_once('util.inc');
$mode = $argv[1] ?? '';
$users = &config_read_array('system', 'user');
foreach ($users as &$u) {
  if (($u['name'] ?? '') !== 'root') {
    continue;
  }
  if ($mode === 'get') {
    $text = isset($u['authorizedkeys']) ? base64_decode($u['authorizedkeys']) : '';
    echo str_replace("\r", '', $text);
    exit(0);
  }
  if ($mode === 'set') {
    $u['authorizedkeys'] = base64_encode(file_get_contents($argv[2]));
    local_user_set($u);
    write_config('SysMaint: managed SSH keys for root updated');
    exit(0);
  }
}
fwrite(STDERR, "user root not found in config\n");
exit(1);
EOF_PHP
  /usr/local/bin/php "$php_file" get > "$cur"
  merge_config_keys "$cur" > "$new"
  if awk 'NF' "$cur" | cmp -s - "$new"; then
    echo "OPNsense: managed keys in config.xml unchanged"
  else
    /usr/local/bin/php "$php_file" set "$new"
    echo "OPNsense: managed keys written to config.xml (previous version in /conf/backup)"
  fi
  rm -f "$php_file" "$cur" "$new"
}

apply_ha_addon() {
  token="$(ha_token)"
  api="http://supervisor/addons/self"
  opts="$(mktemp)"
  cur="$(mktemp)"
  new="$(mktemp)"
  curl -fsS -H "Authorization: Bearer $token" "$api/info" | jq -c '.data.options' > "$opts"
  if jq -e '.authorized_keys | type == "array"' "$opts" >/dev/null 2>&1; then
    path='.authorized_keys'
  elif jq -e '.ssh.authorized_keys | type == "array"' "$opts" >/dev/null 2>&1; then
    path='.ssh.authorized_keys'
  else
    echo "Home Assistant add-on: no authorized_keys option found" >&2
    rm -f "$opts" "$cur" "$new"
    return 1
  fi
  jq -r "${path}[]" "$opts" > "$cur"
  merge_config_keys "$cur" > "$new"
  if awk 'NF' "$cur" | cmp -s - "$new"; then
    echo "Home Assistant add-on: managed keys in add-on options unchanged"
  else
    mkdir -p /data/.ssh
    cp -f "$cur" /data/.ssh/authorized_keys.sysmaint.bak
    jq -c --rawfile k "$new" "$path = (\$k | split(\"\\n\") | map(select(length > 0))) | {options: .}" "$opts" \
      | curl -fsS -X POST -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d @- "$api/options" >/dev/null
    # The add-on writes authorized_keys from its options on start. Restart it
    # detached: the restart ends this SSH session.
    detach=""
    command -v setsid >/dev/null 2>&1 && detach="setsid"
    SYSMAINT_TOKEN="$token" $detach nohup sh -c 'sleep 5; curl -fsS -X POST -H "Authorization: Bearer $SYSMAINT_TOKEN" http://supervisor/addons/self/restart' </dev/null >/dev/null 2>&1 &
    echo "Home Assistant add-on: managed keys written to add-on options (previous list in /data/.ssh/authorized_keys.sysmaint.bak), add-on restart scheduled"
  fi
  rm -f "$opts" "$cur" "$new"
}

apply_file() {
  AUTH_DIR="/root/.ssh"
  AUTH_FILE="${AUTH_DIR}/authorized_keys"
  BACKUP_FILE="${AUTH_FILE}.bak"
  TMP_FILE="$(mktemp)"

  mkdir -p "$AUTH_DIR"
  chmod 700 "$AUTH_DIR"

  if [ -f "$AUTH_FILE" ]; then
    cp -f "$AUTH_FILE" "$BACKUP_FILE"
  fi

  if [ "$RESET_KEYS" = "1" ]; then
    : > "$TMP_FILE"
  elif [ -f "$AUTH_FILE" ]; then
    awk -v begin="$MANAGED_BEGIN" -v end="$MANAGED_END" "
      \$0 == begin { skip = 1; next }
      \$0 == end { skip = 0; next }
      skip == 0 { print }
    " "$AUTH_FILE" > "$TMP_FILE"
  else
    : > "$TMP_FILE"
  fi

  if [ -s "$TMP_FILE" ]; then
    printf "\n" >> "$TMP_FILE"
  fi

  printf "%s\n" "$MANAGED_BEGIN" >> "$TMP_FILE"
  cat "$TMP_MANAGED" >> "$TMP_FILE"
  printf "%s\n" "$MANAGED_END" >> "$TMP_FILE"

  TMP_DEDUP="$(mktemp)"
  awk 'NF && !seen[$0]++' "$TMP_FILE" > "$TMP_DEDUP"
  chmod 600 "$TMP_DEDUP"
  if [ -L "$AUTH_FILE" ]; then
    # Symlink beibehalten (z. B. Proxmox: /etc/pve/priv/authorized_keys im
    # Cluster-Dateisystem). install wuerde den Link durch eine lokale Datei
    # ersetzen; beim naechsten Boot fuegt Proxmox diese wieder an die
    # Cluster-Datei an -> doppelte Bloecke, Datei waechst mit jedem Lauf.
    # Ziel direkt ueberschreiben, Rechte/Eigentuemer des Ziels bleiben.
    AUTH_TARGET="$(readlink -f "$AUTH_FILE")"
    cat "$TMP_DEDUP" > "$AUTH_TARGET"
  else
    install -m 600 "$TMP_DEDUP" "$AUTH_FILE"
  fi
  rm -f "$TMP_FILE" "$TMP_DEDUP"
}

case "$(detect_platform)" in
  opnsense) apply_opnsense ;;
  ha-addon) apply_ha_addon ;;
  *) apply_file ;;
esac
rm -f "$TMP_MANAGED"
EOF_REMOTE
)

remote_script=${remote_script_template//__RESET_KEYS__/$RESET_KEYS}
remote_script=${remote_script//__MANAGED_KEYS__/$managed_keys}

if (( RESET_KEYS == 1 )); then
  info "Aktualisiere authorized_keys auf ${Name} im Reset-Modus"
else
  info "Aktualisiere authorized_keys auf ${Name}"
fi
run_ssh_sh "$remote_script"
