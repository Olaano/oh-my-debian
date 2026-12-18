# Oh My Debian (OMD)

A lightweight, keyboard-driven Debian desktop framework for older hardware.

Oh My Debian (OMD) is an independent, open-source project that turns a minimal Debian 13 (Trixie) installation into a fast, reliable, and comfortable X11 desktop environment. It is designed for older Intel and AMD processors and graphics, systems with 2–8 GB of RAM, and both legacy BIOS and UEFI firmware.

> **Project status:** Active development. The repository now includes an installer
> orchestrator, read-only preflight, package planning/installation, and managed
> configuration deployment modules, along with an initial X11/i3 desktop
> configuration set. Hardware diagnostics, standalone uninstall, full system
> rollback, and release-level hardware/VM validation are not yet complete.

## Mission

OMD exists to provide a professional, reproducible desktop experience on hardware that modern distributions increasingly overlook. The project prioritizes:

- **Low resource usage** — optimized for systems with 4 GB of RAM.
- **Older hardware** — Intel and AMD platforms, integrated graphics, HDDs, and SATA SSDs.
- **Keyboard-driven workflow** — X11 with i3 as the initial desktop stack.
- **Debian-native packages** — minimal external dependencies, maximum compatibility.
- **Safety and reversibility** — no storage changes, no encryption interference, and a documented rollback path.
- **Capability-aware behavior** — features adapt to the hardware rather than assuming modern capabilities.

OMD is not an operating-system installer. It is a desktop framework layered on top of an existing Debian system.

## Target Hardware

| Requirement | Minimum | Recommended |
|---|---|---|
| Distribution | Debian 13 Trixie (amd64) | Debian 13 Trixie (amd64) |
| RAM | 2 GB | 4 GB |
| CPU | Older Intel / AMD | Dual-core or better |
| Graphics | Older Intel / AMD integrated | Older Intel / AMD integrated |
| Firmware | Legacy BIOS | UEFI |
| Storage | HDD | SATA SSD |
| Display stack | X11 with i3 | X11 with i3 |

See [docs/HARDWARE_SUPPORT.md](docs/HARDWARE_SUPPORT.md) for the capability matrix and non-goals.

## Current implementation

| Area | Current state |
|---|---|
| Installer orchestration | Implemented; coordinates preflight, package, and configuration phases |
| Preflight | Read-only checks implemented |
| Packages | Package planning and Debian package installation implemented |
| Configuration deployment | Dry-run by default; explicit apply, backups, manifest, and failure rollback |
| Desktop configuration | Initial i3, terminal, launcher, bar, notification, compositor, X11, and theme files |
| Fcitx 5 | Startup helper exists; input profile remains opt-in |
| Hardware diagnostics | Planned; no complete diagnostics/reporting subsystem yet |
| Standalone rollback/uninstall | Planned; not implemented |
| Adaptive hardware behavior | Planned; not implemented as a complete capability system |

The configuration deployment module protects existing files through backups and
a deployment manifest. Its failure rollback applies to the configuration
deployment transaction; it does not uninstall packages or provide a complete
system-wide rollback. Existing `i3/local.conf` is preserved when present.

Core contracts include storage and encryption non-interference, Debian-native
package preference, no unnecessary background daemons, and careful handling of
existing user configuration. Requirements such as display-manager preservation,
hardware adaptation, and optional ZRAM remain subject to implementation and
validation.

The full design and implementation boundaries are documented in
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Documentation

- [Architecture](docs/ARCHITECTURE.md)
- [Hardware Support](docs/HARDWARE_SUPPORT.md)
- [Roadmap](docs/ROADMAP.md)
- [Testing](docs/TESTING.md)
- [Third-Party Notices](THIRD_PARTY_NOTICES.md)
- [Contributing](CONTRIBUTING.md)
- [Changelog](CHANGELOG.md)

## Project Independence

OMD is an independent project. It is not a fork of Omarchy and is not affiliated with, endorsed by, or sponsored by Omarchy, Basecamp, DHH, or any other desktop project.

## License

Oh My Debian is released under the MIT License. See [LICENSE](LICENSE).
