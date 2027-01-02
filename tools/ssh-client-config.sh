#!/usr/bin/env bash
# Pflegt die SSH-Client-Konfiguration auf dem lokalen System (Management-Host).
#
# Erzeugt aus dem Inventar einen markierten Block mit Host-Kurznamen, damit
# "ssh <Name>" auch fuer Systeme funktioniert, die nur ueber einen Jump-Host
# erreichbar sind. Wird von manage.sh nach jedem Lauf der SSH-Key-Aufgabe
# aufgerufen und laesst sich auch einzeln starten.
#
# Verwendung:
#   tools/ssh-client-config.sh [--dry-run]
#
# Konfiguration (config.sh):
#   SSH_CLIENT_CONFIG       jump = nur Systeme mit Jump-Host (Standard)
#                           all  = alle Systeme mit KY=1
#                           off  = Funktion abgeschaltet
#   SSH_CLIENT_CONFIG_FILE  Zieldatei, Standard ~/.ssh/config
#
# Eintraege ausserhalb des Blocks bleiben unveraendert. Der Block steht beim
# ersten Lauf am Dateiende: ssh nimmt je Option den ersten Treffer, manuelle
# Eintraege davor haben deshalb Vorrang.
#
# Exit-Code: 0 = OK, 1 = Fehler (Zieldatei bleibt dann unveraendert)

set -euo pipefail

BASE_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)

if [[ -z ${SYSTEMS_FILE:-} ]]; then
  SYSTEMS_FILE=$BASE_DIR/.Systems.sh
  [[ -r /etc/sysmaint/.Systems.sh ]] && SYSTEMS_FILE=/etc/sysmaint/.Systems.sh
fi
if [[ -z ${CONFIG_FILE:-} ]]; then
  CONFIG_FILE=$BASE_DIR/config.sh
  [[ -r /etc/sysmaint/config.sh ]] && CONFIG_FILE=/etc/sysmaint/config.sh
fi

source "$BASE_DIR/lib/common.sh"
if [[ -r $CONFIG_FILE ]]; then
  # shellcheck source=/dev/null
  source "$CONFIG_FILE"
fi

MANAGED_BEGIN="# BEGIN SYSMAINT MANAGED HOSTS"
MANAGED_END="# END SYSMAINT MANAGED HOSTS"
: "${SSH_CLIENT_CONFIG:=jump}"
: "${SSH_CLIENT_CONFIG_FILE:=$HOME/.ssh/config}"
DRY_RUN=0

while (( $# > 0 )); do
  case $1 in
    --dry-run) DRY_RUN=1 ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    *) err "Unbekannte Option für ssh-client-config.sh: $1"; exit 1 ;;
  esac
  shift
done

case $SSH_CLIENT_CONFIG in
  jump|all) ;;
  off)
    info "SSH-Client-Konfiguration: abgeschaltet (SSH_CLIENT_CONFIG=off)"
    exit 0
    ;;
  *)
    err "SSH_CLIENT_CONFIG: unbekannter Wert '$SSH_CLIENT_CONFIG' (erlaubt: jump, all, off)"
    exit 1
    ;;
esac

require_file "$SYSTEMS_FILE"
# shellcheck source=/dev/null
source "$SYSTEMS_FILE"
# .Systems.sh setzt IFS=$'\n' und stellt es nicht wieder her.
IFS=$' \t\n'

# Symlink beibehalten: das Ziel ersetzen, nicht den Link.
TARGET=$SSH_CLIENT_CONFIG_FILE
[[ -L $TARGET ]] && TARGET=$(readlink -f "$TARGET")
TARGET_DIR=$(dirname -- "$TARGET")

WORK_DIR=$(mktemp -d)
NEW_FILE=
trap 'rm -rf "$WORK_DIR"; [[ -z $NEW_FILE ]] || rm -f "$NEW_FILE"' EXIT
BLOCK=$WORK_DIR/block
CURRENT=$WORK_DIR/current
MERGED=$WORK_DIR/merged

# --- Block aus dem Inventar erzeugen ---------------------------------------
declare -A EXPECTED=()
ORDER=()
: > "$WORK_DIR/hosts"

for LINE in "${HOSTNAMES[@]}"; do
  [[ $LINE == \#* ]] && continue
  if [[ $LINE == \!* ]]; then
    header
    continue
  fi
  element
  [[ -n ${Name:-} && ${KY:-0} == 1 ]] || continue
  [[ -n ${JP:-} || $SSH_CLIENT_CONFIG == all ]] || continue

  # Nur unverfaengliche Zeichen: keine Muster (*, ?, !) und keine Optionen.
  for value in "$Name" "$IP" "${JP:-x}"; do
    if [[ ! $value =~ ^[A-Za-z0-9][A-Za-z0-9._:-]*$ ]]; then
      warn "SSH-Client-Konfiguration: $Name ausgelassen, ungültiger Wert '$value'"
      continue 2
    fi
  done

  alias=${Name,,}
  if [[ -n ${EXPECTED[$alias]+x} ]]; then
    warn "SSH-Client-Konfiguration: $Name mehrfach im Inventar, nur der erste Eintrag zählt"
    continue
  fi
  EXPECTED["$alias"]=${IP,,}
  ORDER+=("$alias")

  {
    if [[ $alias == "$Name" ]]; then
      printf 'Host %s\n' "$alias"
    else
      printf 'Host %s %s\n' "$alias" "$Name"
    fi
    printf '    HostName %s\n' "$IP"
    printf '    User %s\n' "$SSH_USER"
    [[ -z ${JP:-} ]] || printf '    ProxyJump %s@%s\n' "$SSH_USER" "$JP"
    printf '\n'
  } >> "$WORK_DIR/hosts"
done

# Ohne passende Systeme bleibt ein vorhandener Block als leere Huelle stehen:
# "Match all" beendet den letzten Host-Abschnitt. Fiele es weg, wuerden manuelle
# Zeilen nach dem Block nur noch fuer den Host-Abschnitt davor gelten.
{
  printf '%s\n' "$MANAGED_BEGIN"
  printf '# Von SysMaint aus dem Inventar erzeugt, Aenderungen hier werden ueberschrieben.\n'
  cat "$WORK_DIR/hosts"
  printf 'Match all\n'
  printf '%s\n' "$MANAGED_END"
} > "$BLOCK"

# --- In die bestehende Datei einsetzen -------------------------------------
if [[ -e $TARGET ]]; then
  cat -- "$TARGET" > "$CURRENT"
else
  : > "$CURRENT"
fi

# Unvollstaendige Marken: nicht raten, sonst gingen manuelle Zeilen verloren.
if ! awk -v b="$MANAGED_BEGIN" -v e="$MANAGED_END" '
  $0 == b { if (open || seen) bad = 1; open = 1; seen = 1 }
  $0 == e { if (!open) bad = 1; open = 0 }
  END { exit (bad || open) ? 1 : 0 }
' "$CURRENT"; then
  err "SSH-Client-Konfiguration: SysMaint-Marken in $TARGET beschädigt oder doppelt, Datei bleibt unverändert"
  exit 1
fi

if grep -Fxq -- "$MANAGED_BEGIN" "$CURRENT"; then
  awk -v b="$MANAGED_BEGIN" -v e="$MANAGED_END" -v block="$BLOCK" '
    $0 == b { skip = 1; while ((getline l < block) > 0) print l; next }
    $0 == e { skip = 0; next }
    !skip { print }
  ' "$CURRENT" > "$MERGED"
else
  cat "$CURRENT" > "$MERGED"
  if (( ${#ORDER[@]} > 0 )); then
    if [[ -s $CURRENT ]]; then
      # fehlenden Zeilenumbruch am Dateiende ergaenzen, dann eine Leerzeile
      [[ -z $(tail -c 1 "$CURRENT") ]] || printf '\n' >> "$MERGED"
      [[ -z $(tail -n 1 "$CURRENT") ]] || printf '\n' >> "$MERGED"
    fi
    cat "$BLOCK" >> "$MERGED"
  fi
fi

# --- Pruefen: ssh muss die neue Datei lesen koennen ------------------------
for alias in "${ORDER[@]}"; do
  if ! resolved=$(ssh -G -F "$MERGED" "$alias" 2>"$WORK_DIR/ssh.err"); then
    err "SSH-Client-Konfiguration: ssh lehnt die neue Fassung ab, $TARGET bleibt unverändert: $(head -n 1 "$WORK_DIR/ssh.err")"
    exit 1
  fi
  actual=$(awk '$1 == "hostname" { print $2; exit }' <<< "$resolved")
  if [[ ${actual,,} != "${EXPECTED[$alias]}" ]]; then
    warn "SSH-Client-Konfiguration: für $alias hat ein manueller Eintrag Vorrang ($actual statt ${EXPECTED[$alias]})"
  fi
done

if cmp -s "$CURRENT" "$MERGED"; then
  info "SSH-Client-Konfiguration: $TARGET unverändert (${#ORDER[@]} Systeme)"
  exit 0
fi

if (( DRY_RUN == 1 )); then
  info "SSH-Client-Konfiguration: Probelauf, $TARGET wird nicht geändert"
  diff -u "$CURRENT" "$MERGED" || true
  exit 0
fi

# --- Atomar ersetzen, Rechte und Eigentuemer beibehalten -------------------
if [[ ! -d $TARGET_DIR ]]; then
  mkdir -p "$TARGET_DIR"
  chmod 700 "$TARGET_DIR"
fi
NEW_FILE=$(mktemp "$TARGET_DIR/.sysmaint-config.XXXXXX")
cat "$MERGED" > "$NEW_FILE"
if [[ -e $TARGET ]]; then
  cp -p -- "$TARGET" "$TARGET.sysmaint.bak"
  chown --reference="$TARGET" "$NEW_FILE"
  chmod --reference="$TARGET" "$NEW_FILE"
fi
mv -f -- "$NEW_FILE" "$TARGET"
NEW_FILE=
info "SSH-Client-Konfiguration: $TARGET aktualisiert (${#ORDER[@]} Systeme)"
