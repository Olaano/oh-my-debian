# Agent Instructions

This repository is developed with assistance from AI agents. All agents must
follow these rules.

## Scope

- Use [docs/ROADMAP.md](docs/ROADMAP.md) as the source of truth for project
  scope and implementation status.
- Work on the active phase and its explicitly listed tasks. Do not mark a task
  complete unless its implementation and required validation exist.
- Keep documentation aligned with the actual repository state; distinguish
  implemented, partially implemented, and planned behavior.

## Safety

- Never use `sudo`, root, or privilege escalation.
- Never install, remove, or modify system packages on the host.
- Never modify the host operating system.
- Never partition, format, mount, or modify disks or encryption.
- Never collect or commit private hardware data (serials, usernames, MAC
  addresses, hostnames).

## Repository Rules

- Do not work directly on `main`. Use a feature branch.
- Do not commit or push unless explicitly instructed.
- Inspect existing files before overwriting them.
- Do not create empty directories for future features.

## Architecture Contracts

All changes must comply with [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md):

1. Separation of installation, runtime commands, configurations, and
   diagnostics.
2. Read-only hardware detection.
3. Managed configuration copies, preservation of selected user files, and
   recorded backups.
4. Safe configuration deployment with failure rollback; standalone uninstall
   and full system rollback remain separate planned work.
5. Existing display-manager preservation is a requirement, not yet a completed
   implementation.
6. Storage and encryption non-interference.
7. Optional ZRAM only after Debian 13 evaluation.
8. Debian-native package preference.
9. No unnecessary persistent background daemon.
10. Capability-aware hardware support.

## Validation

- Run `shellcheck` on shell scripts.
- Keep documentation valid and consistent.
- Ensure `.github/workflows/validate.yml` passes.
