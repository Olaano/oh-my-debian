# Roadmap

Oh My Debian (OMD) is developed in explicit phases. A phase is complete only
when its documentation, implementation, and tests are all present.

## Phase 0 — Project Foundation (complete)

- [x] Repository structure and documentation.
- [x] Architecture contracts.
- [x] Hardware support matrix.
- [x] Testing guidelines and CI validation.
- [x] Governance files (CONTRIBUTING, AGENTS, LICENSE).

## Phase 1 — Hardware Detection and Diagnostics (planned)

- [ ] Read-only hardware detection library.
- [ ] Sanitized hardware report generator.
- [ ] Capability detection (GPU, RAM, firmware, display manager).
- [ ] Unit and integration tests for diagnostics.

## Phase 2 — Installer Core (in progress)

- [x] Installation plan generation (dry-run first).
- [x] Package planning and installation through Debian-native tooling.
- [x] Managed configuration deployment with backups and a manifest.
- [~] Configuration deployment failure rollback (transaction-level only).
- [ ] Standalone rollback and uninstall procedures.
- [ ] Existing display-manager detection and preservation.

## Phase 3 — Desktop Configuration (in progress)

- [x] Initial i3 configuration and keybindings.
- [x] Initial status bar, terminal, and launcher configuration.
- [~] Theme palettes and active theme selection (general runtime switching and
      user override framework remain future work).
- [ ] Low-memory tuning and optional ZRAM.
- [ ] Graceful compositor fallback.
- [x] Fcitx 5 startup helper; profile remains opt-in.

## Phase 4 — Release Preparation

- [ ] End-to-end testing on reference hardware and VMs.
- [ ] Documentation review.
- [ ] Release packaging and versioning.
- [ ] Public release.

## Future Ideas

- Optional Wayland session.
- Additional architectures.
- Migration tooling for existing dotfiles.
