# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Installer orchestrator integrating preflight, package, and configuration
  deployment phases.
- Read-only preflight module and Debian-native package planning/installation.
- Configuration deployment with dry-run as the default, explicit apply mode,
  backups, a deployment manifest, and failure rollback.
- Initial desktop configuration set for i3, Alacritty, dmenu, Dunst, Polybar,
  Picom, X11, and theme palettes.
- Fcitx 5 startup helper and opt-in Amharic input profile.
- Initial project documentation, architecture contracts, hardware support
  guidance, roadmap, testing guidance, and governance files.
- GitHub Actions validation workflow.
