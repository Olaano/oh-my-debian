# Contributing to Oh My Debian

Thank you for your interest in Oh My Debian (OMD). This project is
independent, community-driven, and focused on lightweight, keyboard-driven
Debian desktops for older hardware.

## Before You Start

- Read [README.md](README.md) and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).
- Understand the [architecture contracts](docs/ARCHITECTURE.md) — especially
  reversibility, storage non-interference, and read-only diagnostics.
- Never include private hardware reports, usernames, serial numbers, MAC
  addresses, or hostnames in issues, commits, or pull requests.

## Development Workflow

1. Create a feature branch. Do not work directly on `main`.
2. Keep changes focused and documented.
3. Run validation locally:
   - `shellcheck` on any shell scripts.
   - Keep Markdown and EditorConfig formatting consistent.
4. Open a pull request with a clear description and test evidence.

## Commit Messages

Use clear, imperative commit messages. Examples:

- `docs: add architecture contracts`
- `feat(detect): add read-only RAM detection`
- `fix(installer): restore backup on rollback`

## Testing

See [docs/TESTING.md](docs/TESTING.md). Do not claim that tests have passed
unless they have been run.

## Licensing

By contributing, you agree that your contributions are licensed under the MIT
License.

## Independence

OMD is not an Omarchy fork and is not affiliated with any other project.
Contributions must not introduce code that violates third-party licenses.
