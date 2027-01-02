# SysMaint

SysMaint is a shell-based maintenance toolkit for administering multiple Linux systems from one management host. This repository is intentionally publishable: it contains only example inventory data, example public keys, and generic configuration snippets.

For productive use, keep real host inventories, SSH public keys, jump hosts, syslog destinations, and similar internal data outside the repository. The published code now prefers external runtime files under `/etc/sysmaint` and falls back to the in-repo examples only when no external files are present.

## What it does

- Runs updates on selected Debian, Proxmox, Univention, and SUSE systems.
- Rolls out a managed SSH key block while leaving manual `authorized_keys` entries outside that block untouched.
- Maintains host aliases for systems behind a jump host in the SSH client configuration of the management host.
- Deploys rsyslog forwarding.
- Installs a baseline shell configuration.
- Generates local AutoFS mapping files on the management host.
- Synchronizes Proxmox guests into the inventory template.
- Writes console output live and also stores the latest run log and status summary.

## Repository layout

- `config.sh`: example runtime defaults
- `.Systems.sh`: example inventory with per-host feature flags
- `manage.sh`: central runner
- `lib/common.sh`: shared SSH, SCP, filtering, and logging helpers
- `tasks/update_task.sh`: update logic
- `tasks/keys_task.sh`: SSH key rollout
- `tasks/rsyslog_task.sh`: rsyslog rollout
- `tasks/shell_task.sh`: shell baseline rollout
- `tasks/autofs_task.sh`: local AutoFS file generation
- `run-*.sh`: convenience wrappers around `manage.sh`
- `scripts/`: helper scripts for checks, PR workflow, and releases
- `repository/`: example shell and editor dotfiles
  `repository/aliases/` contains the staged shell alias snippets, `.bash_aliases` remains a flat fallback
- `keys/`: example public key files for the key rollout
  `keys/managed/` contains the normal managed keys, `keys/backup.pub` stays separate
- `logs/`: runtime output directory, kept out of versioned logs by `.gitignore`

## Runtime defaults

The published repository prefers external runtime files:

- inventory: `/etc/sysmaint/.Systems.sh`
- config: `/etc/sysmaint/config.sh`
- key directory: `/etc/sysmaint/keys`
- shell repository overrides: `/etc/sysmaint/repository`

If those files do not exist, SysMaint falls back to the example files inside the repository. This keeps the Git repository publishable while making productive use safer by default.

## Quick start

```bash
chmod +x manage.sh run-*.sh tasks/*.sh
./run-update.sh full
./run-update.sh full --jobs 6
./run-keys.sh full
./run-rsyslog.sh full
./run-shell.sh full
./run-autofs.sh full
./run-autofs.sh full --reset
./run-proxmox.sh --dry-run
./run-status.sh
./run-unattended.sh                 # audit unattended-upgrades (read-only)
./run-unattended.sh apply           # reconcile fleet (opt-in, changing)
```

To run against one exact host entry from `.Systems.sh`:

```bash
./run-update.sh only app-01.example.net
./run-shell.sh only 192.0.2.10
./run-keys.sh only 192.0.2.20 192.0.2.21
./run-keys.sh only 192.0.2.20 --reset
```

`only` accepts multiple blank-separated values and matches case-insensitively only against the exact `IP` field from `.Systems.sh`.
Running against all matching systems now requires the explicit argument `full`.
`--jobs N` enables bounded parallel host execution. The default comes from `DEFAULT_JOBS` in `config.sh` and ships as `8`.

For SSH keys, `--reset` removes all non-SysMaint entries from `authorized_keys` on the selected targets and rebuilds the file from the managed key set only.

## Configuration model

Each inventory entry carries flags that decide which task is active for that target:

- `UP`: run OS updates
- `FR`: force reboot scheduling after updates
- `BK`: include the backup public key in the managed SSH key block
- `KY`: manage SSH keys
- `RS`: deploy rsyslog forwarding
- `SH`: deploy shell baseline files
- `AF`: generate AutoFS files for the host
- `JP`: jump host for SSH and SCP access
- `SG`: optional comma-separated shell groups for shell rollout
- `Host`: optional parent host or hypervisor for reboot dependency handling
- `RB`: optional reboot delay in minutes for that system

## Alias groups

Shell aliases are deployed in three stages, with the most specific files appended last:

- `base_<name>.sh`: always included for `SH=1` systems, alphabetically
- `group_<name>.sh`: included when `SG=<name>` is set in `.Systems.sh`
- `host_<Name>.sh`: included automatically when a matching host-specific file exists

File lookup is case-insensitive. For productive environments, keep private or host-specific alias files in `/etc/sysmaint/repository/aliases` instead of committing them to Git.

## Change control

The repository is intended to be operated with GitHub branch protection on `main`:

- no direct unreviewed changes to `main`
- changes go through commits and pull requests
- branch history stays versioned and revertible

Operationally, that means:

1. Work in a branch.
2. Commit the change.
3. Open a pull request.
4. Review and merge.

See [CONTRIBUTING.md](CONTRIBUTING.md) for the exact workflow.

## Workflow helpers

The repository includes small helper scripts for disciplined GitHub usage:

- `./scripts/start-branch.sh fix ssh-key-rollout`
- `./scripts/check.sh`
- `./scripts/open-pr.sh`
- `./scripts/release.sh v0.2.0 "Short release title"`
- `./scripts/update-local.sh`
- `./scripts/link-runtime-overrides.sh`

Release notes are tracked in [CHANGELOG.md](CHANGELOG.md).

When external runtime files exist, the local clone can also expose them transparently via:

- `.Systems.override.sh` -> `/etc/sysmaint/.Systems.sh`
- `config.override.sh` -> `/etc/sysmaint/config.sh`
- `keys.override` -> `/etc/sysmaint/keys`
- `repository.override` -> `/etc/sysmaint/repository`

## Sensitive data strategy

This repository is designed to stay free of infrastructure secrets and internal naming:

- `.Systems.sh` ships with example hosts only.
- `keys/managed/*.pub` and `keys/backup.pub` contain example public keys only.
- `logs/last_run.log` and `logs/last_run.status` are not stored in Git.
- RSyslog defaults use generic values.
- Example shell dotfiles and alias snippets contain no internal hostnames or private paths.

For real environments, prefer one of these approaches:

1. Keep the repository untouched and run with external files:
   `SYSTEMS_FILE=/etc/sysmaint/.Systems.sh KEY_DIR=/etc/sysmaint/keys ./run-keys.sh`
2. Replace the example files locally after clone and keep them in a private branch.
3. Maintain sensitive runtime files outside Git and deploy them separately.

## Documentation

- Installation: [INSTALL.md](INSTALL.md)
- Operations and task behavior: [OPERATIONS.md](OPERATIONS.md)
- Change and release workflow: [CONTRIBUTING.md](CONTRIBUTING.md)
- Release history: [CHANGELOG.md](CHANGELOG.md)

## Notes

- Logging supplements console output; it does not replace it.
- Reboots are queued during update runs and scheduled only after all hosts were processed.
- Reboot delays can be controlled globally with `DEFAULT_REBOOT_DELAY` and `LOCAL_REBOOT_DELAY` in `config.sh`, or per host with the optional `RB` inventory field.
- The SSH key task maintains exactly one backup file: `/root/.ssh/authorized_keys.bak`.
- The SSH key task replaces only the marked SysMaint block in `authorized_keys`.
- Normal managed SSH keys are read from `keys/managed/*.pub` or `/etc/sysmaint/keys/managed/*.pub`.
- `repository/.bash_aliases` remains supported as a backward-compatible fallback when no `repository/aliases/` directory exists yet.
- `repository/.bash_local` remains supported as a backward-compatible fallback when no `repository/aliases/` directory exists yet.
- `keys/new_user.pub` and `keys/old_user.pub` remain supported as a backward-compatible fallback if no managed-key directory exists yet.
- The backup key exists only on systems with `BK=1` inside the managed block and stays separate as `backup.pub`.
- Managed keys are written with a blank line between entries for readability.
- Shell packages can be configured per OS family through variables like `SHELL_PACKAGES_D` in `config.sh`.
- AutoFS checks the required local packages on the management host and installs missing ones when supported.
- RSyslog forwarding can be configured through `RSYSLOG_TARGET_HOST`, `RSYSLOG_TARGET_PORT`, and `RSYSLOG_TARGET_PROTOCOL` in `config.sh`.
- The AutoFS task works locally on the management host.
