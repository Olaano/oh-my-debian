# Architecture

Oh My Debian (OMD) is structured around a set of strict architectural
contracts. These contracts ensure that the project remains safe, reversible,
and respectful of the host system.

## Separation of Concerns

OMD is divided into four independent layers:

1. **Installation** — The current installer orchestrator coordinates read-only
   preflight, package handling, and configuration deployment. Full system
   reversibility and uninstall are still planned.
2. **Runtime Commands** — User-facing operations that should not require root
   privileges or silently modify the system. The runtime command surface is
   currently limited; a general runtime management layer is future work.
3. **Configurations** — OMD-managed configuration files are deployed through
   the configuration module. The module supports dry-run by default, explicit
   apply, backups, a manifest, and rollback when its deployment transaction
   fails. Existing `i3/local.conf` is preserved when present.
4. **Diagnostics** — Read-only hardware detection and health reporting are
   architectural requirements. A complete diagnostics subsystem is planned
   and is not yet implemented.

No layer may bypass the contracts of another. In particular, runtime commands
must not perform installation tasks, and diagnostics must remain strictly
read-only.

## Read-Only Hardware Detection

Hardware detection must:

- Use read-only system interfaces (`/proc`, `/sys`, `lscpu`, `lspci`, `lsblk`,
  `free`, etc.).
- Never write to hardware, firmware, or kernel interfaces.
- Never require root privileges.
- Never collect or store personally identifiable information (usernames,
  serial numbers, MAC addresses, hostnames) in any report committed to the
  repository.

Reports generated locally are private and must be excluded from version
control via `.gitignore`.

## Managed Configuration Copies, User Overrides and Backups

- OMD ships **managed configuration copies** (templates and defaults).
- The current deployment module backs up files before replacing them and records
  deployment state in a manifest.
- Existing `i3/local.conf` is preserved when present. This is a specific
  preservation rule, not yet a general-purpose user-override framework.
- Backups and local deployment state are not committed to the repository.
- Future upgrades must continue to avoid silently overwriting user
  customizations.

## Reversible Installation and Rollback

The current configuration deployment module has transaction-level failure
rollback: if deployment fails, it attempts to remove newly created managed
files and restore replaced files from their backups. This behavior has been
tested in isolated development fixtures.

This is not a complete system rollback. The following remain planned:

- Track package ownership and safely uninstall only OMD-installed packages.
- Restore configuration changes across a completed installation.
- Revert display-manager and session changes, if any are introduced.
- Provide a standalone, documented rollback/uninstall procedure.

No installation step may become irreversible without explicit and documented
user consent.

## Existing Display-Manager Preservation

- OMD must detect and preserve existing display managers (GDM, LightDM, SDDM,
  etc.) before making any session-related changes.
- OMD must not force a specific display manager or replace an existing one
  without consent.
- Complete detection and preservation behavior is a requirement for a future
  installer phase; it must not be described as implemented until validated.
- If no display manager is present, OMD may offer a minimal, documented option
  (e.g., `startx`), but this must never be assumed.

## Storage and Encryption Non-Interference

OMD is a desktop framework, not an operating-system installer. It must never:

- Partition, format, resize, or mount disks.
- Modify LUKS headers, encryption keys, or filesystem metadata.
- Change bootloader configuration beyond what is strictly required for the
  desktop session, and only with explicit user consent.

OMD operates strictly within the existing filesystem and user account.

## Optional ZRAM after Debian 13 Evaluation

- ZRAM can improve responsiveness on low-RAM systems (2–4 GB).
- Debian 13 (Trixie) may ship its own ZRAM integration (e.g., `zram-tools`).
- OMD must evaluate the Debian-native option first. If ZRAM is offered, it must
  be **opt-in**, documented, and reversible.
- OMD must not enable ZRAM silently or replace Debian's native configuration.

## Debian-Native Package Preference

- OMD prefers packages available in the official Debian repositories.
- External PPAs, third-party repositories, Flatpaks, Snaps, and source builds
  are avoided unless there is no viable Debian-native alternative, and any
  exception must be documented.
- Package pins and preferences must be handled transparently.

## No Unnecessary Persistent Background Daemon

- OMD avoids long-running background daemons.
- Configuration is applied through event-driven mechanisms (session startup,
  user commands) rather than custom daemons.
- Systemd user services are used only when a Debian-native service cannot
  provide the required behavior.

## Capability-Aware Hardware Support

- Hardware support is intended to be **capability-aware**, not
  assumption-based.
- A future diagnostics layer should detect features (GPU acceleration,
  compositor support, firmware type, available RAM) and allow configuration to
  adapt accordingly.
- Graceful degradation on very old hardware is a target, not a claim about
  current behavior.
- Implemented and planned capabilities must be distinguished in
  [HARDWARE_SUPPORT.md](HARDWARE_SUPPORT.md).
