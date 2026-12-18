# Testing

Oh My Debian (OMD) values correctness and safety. Testing is divided into
automated validation and manual verification.

## Automated Validation (CI)

The repository includes a GitHub Actions workflow
(`.github/workflows/validate.yml`) that runs on pushes and pull requests. It
performs:

- **ShellCheck** — Static analysis of repository shell scripts.
- **Markdown lint** — Consistency and formatting checks for documentation.
- **EditorConfig check** — Verifies whitespace and indentation rules.

Run the same checks locally before submitting changes. The CI workflow is the
repository-level automated gate; a passing CI run does not replace runtime
testing on supported Debian systems.

## Manual Testing

The following checks are required before a release. Some isolated development
tests have already been run for the current installer and configuration
modules; the full release matrix below has not yet been completed:

- Installation on a clean Debian 13 virtual machine (BIOS and UEFI).
- Installation on a reference low-memory system (2–4 GB RAM).
- Verification that an existing display manager is preserved.
- Verification that no disk, partition, or encryption metadata is modified.
- Configuration deployment failure rollback in isolated fixtures (tested).
- Full installation rollback and uninstall (not implemented; release blocker).
- Desktop session test on older Intel and AMD graphics.

## Honesty Clause

Documentation must not claim that tests have passed unless they have actually
been executed and recorded. Tests performed in isolated development fixtures do not establish full
compatibility across Debian installations or physical hardware. Full
installation rollback, uninstall, display-manager preservation, and the
hardware/VM release matrix are **not** considered passed until implemented and
tested.
