# Testing

Oh My Debian (OMD) values correctness and safety. Testing is divided into
automated validation and manual verification.

## Automated Validation (CI)

The repository includes a GitHub Actions workflow
(`.github/workflows/validate.yml`) that runs on pushes and pull requests. It
performs:

- **ShellCheck** — Static analysis of shell scripts (when any exist).
- **Markdown lint** — Consistency and formatting checks for documentation.
- **EditorConfig check** — Verifies whitespace and indentation rules.

The workflow deliberately handles the absence of implementation scripts
gracefully. During Phase 0, there are no shell scripts, and the ShellCheck job
reports success without running analysis.

## Manual Testing

Once implementation begins, the following manual checks are required before any
release:

- Installation on a clean Debian 13 virtual machine (BIOS and UEFI).
- Installation on a reference low-memory system (2–4 GB RAM).
- Verification that an existing display manager is preserved.
- Verification that no disk, partition, or encryption metadata is modified.
- Rollback test: every installation step can be reverted.
- Desktop session test on older Intel and AMD graphics.

## Honesty Clause

Documentation must not claim that tests have passed unless they have actually
been executed and recorded. Future installer and desktop tests are **not**
considered passed until the corresponding implementation exists and the tests
are run.
