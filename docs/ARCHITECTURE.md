# Architecture

Oh My Debian (OMD) is structured around a set of strict architectural
contracts. These contracts ensure that the project remains safe, reversible,
and respectful of the host system.

## Separation of Concerns

OMD is divided into four independent layers:

1. **Installation** — Prepares the system by installing Debian-native packages,
   copying managed configuration files, and setting up the desktop stack. The
   installer is explicitly reversible.
2. **Runtime Commands** — User-facing commands for daily operations (theme
   switching, updates, diagnostics). Runtime commands must never require root
   privileges and must never silently modify the system.
3. **Configurations** — Managed configuration copies distributed by OMD. User
   overrides are kept separate, and timestamped backups are created before any
   modification.
4. **Diagnostics** — Read-only hardware detection and health reporting.
   Diagnostics never modify the system.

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

## Managed Configuration Copies, User Overrides and Timestamped Backups

- OMD ships **managed configuration copies** (templates and defaults).
- **User overrides** are stored separately from managed files, ensuring that
  upgrades never silently overwrite user customizations.
- Before any managed file is modified, a **timestamped backup** is created next
  to the original (or in a dedicated backup directory).
- Backups are never committed to the repository.

## Reversible Installation and Rollback

Every installation step must be recorded. The project must be able to:

- Uninstall OMD-managed packages without removing user-installed packages.
- Restore previous configuration files from timestamped backups.
- Revert display-manager and session changes.
- Provide a documented rollback procedure.

No installation step may become irreversible without explicit and documented
user consent.

## Existing Display-Manager Preservation

- OMD detects existing display managers (GDM, LightDM, SDDM, etc.) and
  preserves them.
- OMD must not force a specific display manager or replace an existing one
  without consent.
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

- Hardware support is **capability-aware**, not assumption-based.
- OMD detects features (GPU acceleration, compositor support, firmware type,
  available RAM) and adapts its configuration accordingly.
- On very old hardware, OMD degrades gracefully rather than failing to start.
- Every supported capability must be documented in
  [HARDWARE_SUPPORT.md](HARDWARE_SUPPORT.md).
