# Changelog

## Unreleased

- Keys task: after each run, maintain a managed block with host aliases in the
  SSH client configuration of the management host (`~/.ssh/config`), generated
  from the inventory. `ssh <name>` then also works for systems behind a jump
  host. Scope via `SSH_CLIENT_CONFIG` (`jump`, `all`, `off`); manual entries
  stay untouched and take precedence.
- Proxmox sync: new guests inherit the jump host (`JP`) of their Proxmox host; previously they were added without it and every task failed with a connection timeout although the analysis had reached them via the jump host.
- Proxmox sync: commented-out inventory records (same host, VMID and name) count as deliberately disabled and are no longer re-added as new active entries.
- Weekly summary: report unattended-upgrades audit gaps (GAP) as warnings instead of hiding them behind a successful task result.
- Update task: while the pre-update hook holds packages, no automatic reboot is
  queued for the host in that run (also with `FR=1`); previously a pending
  `reboot-required` still queued a reboot that interrupted the protected
  service. Reported by the automated review of #21.
- Update task: optional host-local pre-update hook `/etc/sysmaint/pre-update`
  (Debian/Proxmox). It can hold back packages for one run or defer the update
  of the host; both are reported as new status `DEFERRED` in `manage.sh` and
  in the weekly summary. Use case: do not restart a container runtime while a
  stateful service (e.g. a backup server) is in the middle of a job.
- Keys task: keep a symlinked `authorized_keys` (Proxmox cluster file) instead of replacing it with a local file; fixes duplicated managed blocks piling up in the cluster file after each reboot.
- Add `run-weekly.sh`: weekly run of all tasks with summary and mail report.
- Add `run-verify.sh`: post-run verification (reachability, reboot, keys,
  log freshness in Loki, monitoring problems, backup coverage).
- Add `tools/check_sysmaint_weekly` monitoring plugin and systemd timer units.
- Rewrite `tools/sync-proxmox.sh`: analyse new guests, detect moved/gone guests,
  name and IP drift, stopped guests; report file; Git commit instead of `.bak`.
- Fix `run_ssh` swallowing stdin inside `while read` loops.
- Fix `HOME` unset under systemd: units without `User=` start without `HOME`,
  and under `set -u` every task reading `${HOME}` (e.g. `remove_known_host` in
  the unattended audit and the update task) aborted on every host. `HOME` is
  now derived from the passwd database when missing.
- Fix rsyslog task leaving an invalid configuration behind: the new file is now
  validated with `rsyslogd -N1` and rolled back (previous version restored, or
  the new file removed) on failure. A second `module(load="imjournal")` in
  another drop-in is detected up front and reported instead of written.
- Fix duplicate log lines in Loki: the rsyslog template loaded `imjournal` in
  addition to the distribution's `imuxsock`, while journald forwards everything
  to the syslog socket (`ForwardToSyslog=yes`) — every message arrived twice.
  The template no longer loads `imjournal`; the task sets
  `ForwardToSyslog=yes` explicitly via a journald drop-in, refuses to run when
  `imuxsock` is missing or another file still loads `imjournal`, and removes
  the stale `imjournal.state`.
- rsyslog task no longer leaves `remote_syslog.conf.bak*` files behind and
  removes those of earlier runs (backups are handled centrally).

## v0.3.0 - 2026-08-29

- Fixed SSH `BatchMode` keyword error and race condition in `finish_parallel_job` when `JOBS > 1` — result file was missing for some parallel update tasks (#2611).
- Set `global(localHostname)` in rsyslog configuration to prevent DNS casing variance in Loki log indexing.
- Added `UU_KNOWN_SURP_HOSTS` configuration variable: surplus-only origins on listed hosts are now reported as `KNOWN-ACCEPTED` (`origins=known-surp<N>`) instead of `GAP/drift`, eliminating audit noise for hosts where `apply` is intentionally blocked (e.g. after a Policy-B→A rollback). Hosts with a genuinely missing origin (`miss>0`) are still reported as `GAP` regardless of the list.
- Separated unreachable-host status from audit-failure: hosts that cannot be reached over SSH are now classified as `UNREACHABLE` instead of being grouped with genuine audit errors (#1783, #1837).
- Hardened SSH connection options: added keepalive, hard connection timeout, and repaired broken `SSH_OPTS_BASE` parsing (#11).

## v0.2.0 - 2026-07-03

Accumulated changes published since v0.1.0.

- Added unattended-upgrades audit/apply tooling (`run-unattended.sh` and task) to verify and reconcile automatic security-update coverage across the fleet.
- Set the unattended-upgrades policy to security-only origins to avoid conflicts with externally managed origin drop-ins.
- Added a naming-guard CI gate (on push and pull request) plus a pre-commit hook to keep internal identifiers and secrets out of the public repository.
- Hardened the naming-guard to scan only tracked files and to cover internal domains and secret assignments.
- Set an explicit secure PATH in the remote update scripts so commands resolve under minimal invocation environments.
- Added `fzf` to the shell package set and a screen-reattach convenience alias.
- Added Proxmox host support to inventory sync and staged shell alias groups.
- Split runtime defaults into a dedicated config file and removed an internal hostname from the operations documentation.

## v0.1.0 - 2026-04-06

- Initial publishable SysMaint release.
- Sanitized example inventory, keys, and dotfiles for publication.
- Added installation and operations documentation.
- Added external runtime defaults for `/etc/sysmaint`.
- Documented GitHub-based change and release workflow.
