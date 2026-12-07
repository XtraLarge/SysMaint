#!/usr/bin/env bash
set -euo pipefail

BASE_DIR=${BASE_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)}
source "$BASE_DIR/lib/common.sh"

supports_update() {
  [[ ${BS:-} =~ ^(D|P|U|S)$ ]]
}

queue_reboot_if_needed() {
  local need_reboot=0

  if [[ ${FR:-0} == "1" ]]; then
    need_reboot=1
  elif run_ssh '[[ -f /var/run/reboot-required ]]'; then
    need_reboot=1
  fi

  if (( need_reboot == 1 )); then
    info "Merke Reboot für ${Name} vor"
    printf '%s|%s|%s
' "$Name" "$IP" "${JP:-}" >> "$REBOOT_QUEUE_FILE"
  else
    info "Kein Reboot nötig für ${Name}"
  fi
}

build_update_script() {
  case "${BS:-}" in
    D|P)
      cat <<'REMOTE'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
APT_OPT='-y -qq -o DPkg::Lock::Timeout=600 -o DPkg::Options::=--force-confold -o DPkg::Options::=--force-overwrite -o DPkg::Options::=--force-overwrite-dir --trivial-only=no'
# Auf laufende apt/dpkg-Prozesse warten (apt-daily, unattended-upgrades),
# sonst bricht dpkg --configure -a an der Frontend-Sperre ab.
# unattended-upgrade-shutdown laeuft dauerhaft und hat denselben
# Prozessnamen, deshalb Muster auf bin/unattended-upgrade.
sysmaint_wait_apt() {
  command -v pgrep >/dev/null 2>&1 || return 0
  _w=0
  while pgrep -x apt-get >/dev/null 2>&1 || pgrep -x apt >/dev/null 2>&1 \
     || pgrep -x dpkg >/dev/null 2>&1 || pgrep -f "bin/unattended-upgrade( |$)" >/dev/null 2>&1 \
     || pgrep -x apt.systemd.dai >/dev/null 2>&1; do
    if [ "$_w" -ge 600 ]; then
      echo "apt/dpkg nach 600 s noch belegt, versuche es trotzdem" >&2
      return 0
    fi
    sleep 5
    _w=$((_w + 5))
  done
}
sysmaint_wait_apt
apt-get -o DPkg::Lock::Timeout=600 update
sysmaint_wait_apt
dpkg --configure -a
apt-get $APT_OPT --fix-broken install
apt-get $APT_OPT install sudo at
# Optionaler Host-Hook (OPERATIONS.md, "Pre-update hook"): stdout = Pakete, die
# in diesem Lauf zurueckgehalten werden; Exit-Code != 0 = Update zurueckstellen.
SYSMAINT_HELD=""
if [ -x /etc/sysmaint/pre-update ]; then
  hook_rc=0
  hook_out=$(/etc/sysmaint/pre-update) || hook_rc=$?
  if [ "$hook_rc" -ne 0 ]; then
    echo "SYSMAINT-DEFER: pre-update hook rc=$hook_rc"
    exit 75
  fi
  already_held=$'\n'"$(apt-mark showhold)"$'\n'
  for p in $hook_out; do
    [[ $p =~ ^[a-z0-9][a-z0-9.+-]*$ ]] || continue
    st=$(dpkg-query -W -f='${db:Status-Status}' "$p" 2>/dev/null || true)
    if [ "$st" = installed ] && [[ $already_held != *$'\n'"$p"$'\n'* ]]; then
      SYSMAINT_HELD="$SYSMAINT_HELD $p"
    fi
  done
  if [ -n "$SYSMAINT_HELD" ]; then
    trap 'apt-mark unhold $SYSMAINT_HELD >/dev/null' EXIT
    apt-mark hold $SYSMAINT_HELD >/dev/null
    echo "SYSMAINT-HELD:$SYSMAINT_HELD"
  fi
fi
apt-get $APT_OPT dist-upgrade
apt-get $APT_OPT autoremove --purge
apt-get clean
REMOTE
      ;;
    U)
      cat <<'REMOTE'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
APT_OPT='-y -qq -o DPkg::Lock::Timeout=600 -o DPkg::Options::=--force-confold -o DPkg::Options::=--force-overwrite -o DPkg::Options::=--force-overwrite-dir --trivial-only=no'
# Auf laufende apt/dpkg-Prozesse warten (apt-daily, unattended-upgrades),
# sonst bricht dpkg --configure -a an der Frontend-Sperre ab.
# unattended-upgrade-shutdown laeuft dauerhaft und hat denselben
# Prozessnamen, deshalb Muster auf bin/unattended-upgrade.
sysmaint_wait_apt() {
  command -v pgrep >/dev/null 2>&1 || return 0
  _w=0
  while pgrep -x apt-get >/dev/null 2>&1 || pgrep -x apt >/dev/null 2>&1 \
     || pgrep -x dpkg >/dev/null 2>&1 || pgrep -f "bin/unattended-upgrade( |$)" >/dev/null 2>&1 \
     || pgrep -x apt.systemd.dai >/dev/null 2>&1; do
    if [ "$_w" -ge 600 ]; then
      echo "apt/dpkg nach 600 s noch belegt, versuche es trotzdem" >&2
      return 0
    fi
    sleep 5
    _w=$((_w + 5))
  done
}
sysmaint_wait_apt
apt-get -o DPkg::Lock::Timeout=600 update
sysmaint_wait_apt
dpkg --configure -a
apt-get $APT_OPT --fix-broken install
apt-get $APT_OPT autoremove --purge
apt-get clean
univention-upgrade --noninteractive --ignoressh --ignoreterm
apt-get $APT_OPT install sudo at
REMOTE
      ;;
    S)
      cat <<'REMOTE'
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ZYPPER_OPT='--non-interactive --no-gpg-checks --quiet'
zypper $ZYPPER_OPT refresh
zypper $ZYPPER_OPT install sudo at
zypper $ZYPPER_OPT update
REMOTE
      ;;
    *)
      return 1
      ;;
  esac
}

supports_update || {
  warn "${Name}: Betriebssystem ${BS:-?} für Update nicht unterstützt"
  exit 0
}

remove_known_host
info "Starte Update auf ${Name} (${BS})"
update_log=$(mktemp)
trap 'rm -f "$update_log"' EXIT
set +e
run_ssh_bash "$(build_update_script)" 2>&1 | tee "$update_log"
rc=${PIPESTATUS[0]}
set -e

# rc 75 = pre-update-Hook hat das Update zurueckgestellt -> Task-rc 5 (DEFERRED)
if (( rc == 75 )); then
  warn "${Name}: Update zurueckgestellt (pre-update-Hook auf dem Host)"
  exit 5
elif (( rc != 0 )); then
  exit "$rc"
fi

# Haelt der Hook Pakete zurueck, schuetzt er gerade laufende Dienste: dann auch
# keinen automatischen Neustart vormerken (auch nicht mit FR=1), sonst wuerde der
# Neustart genau das unterbrechen, was der Hook schuetzen soll.
held=$(grep -m1 '^SYSMAINT-HELD:' "$update_log" || true)
if [[ -n $held ]]; then
  warn "${Name}: Pakete in diesem Lauf zurueckgehalten (pre-update-Hook):${held#SYSMAINT-HELD:}"
  warn "${Name}: Automatischer Neustart in diesem Lauf zurueckgestellt (pre-update-Hook aktiv)"
  exit 5
fi

queue_reboot_if_needed
