# Roadmap

Oh My Debian (OMD) is developed in explicit phases. A phase is complete only
when its documentation, implementation, and tests are all present.

## Phase 0 — Project Foundation (current)

- [x] Repository structure and documentation.
- [x] Architecture contracts.
- [x] Hardware support matrix.
- [x] Testing guidelines and CI validation.
- [x] Governance files (CONTRIBUTING, AGENTS, LICENSE).

## Phase 1 — Hardware Detection and Diagnostics

- [ ] Read-only hardware detection library.
- [ ] Sanitized hardware report generator.
- [ ] Capability detection (GPU, RAM, firmware, display manager).
- [ ] Unit and integration tests for diagnostics.

## Phase 2 — Reversible Installer Core

- [ ] Installation plan generation (dry-run first).
- [ ] Package installation through Debian-native tooling.
- [ ] Managed configuration copies and timestamped backups.
- [ ] Rollback and uninstall procedures.
- [ ] Existing display-manager preservation.

## Phase 3 — Desktop Configuration

- [ ] i3 configuration and keybindings.
- [ ] Status bar, terminal, and launcher integration.
- [ ] Theme system with user overrides.
- [ ] Low-memory tuning and optional ZRAM.
- [ ] Graceful compositor fallback.

## Phase 4 — Release Preparation

- [ ] End-to-end testing on reference hardware and VMs.
- [ ] Documentation review.
- [ ] Release packaging and versioning.
- [ ] Public release.

## Future Ideas

- Optional Wayland session.
- Additional architectures.
- Migration tooling for existing dotfiles.
