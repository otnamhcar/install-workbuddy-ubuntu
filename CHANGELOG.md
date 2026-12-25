# Changelog

All notable changes to this repository are documented in this file.

## Unreleased

### Added
- `scripts/install-workbuddy.sh`: Self-contained fresh installer for the international WorkBuddy AI Debian package (`workbuddyai`) on Ubuntu/Linux Mint (`amd64`).
  - CLI modes: default (preflight, confirm, install), `--dry-run`, `--install-updater`, `--help`/`-h`.
  - Refuses to overwrite an existing `workbuddyai` install (exit `3`, directs to `update-workbuddy`), refuses to auto-remove the conflicting China package `workbuddy`, and refuses to install over leftover `/opt` paths.
  - Enforces Debian/Ubuntu OS family check, `amd64` architecture check, `flock` locking, HTTPS-only allowlisted URL & redirect validation, conditional CDN normalization, `dpkg-deb -f/-c` validation, conditional path migration, `chrome-sandbox` verification (no `--no-sandbox`), CLI wrapper/desktop setup, and manual recovery guidance.
- `tests/test-install-workbuddy.sh`: Non-destructive automated test suite covering CLI parsing, existing/conflicting package guards, OS/architecture checks, `/opt` leftover guards, API/JSON/network/URL/redirect rejections, CDN normalization, `--dry-run`, real `dpkg-deb` validation, SHA-256 verification, mocked end-to-end fresh install (space-path and normalized-path `.deb`), `--install-updater` preservation, and `flock` locking.
- `scripts/update-workbuddy.sh`: Secure, non-destructive updater for the international WorkBuddy AI Debian package (`workbuddyai`).
  - CLI modes: default (check, confirm, update), `--check`, `--force`, `--version`, `--dry-run`, `--help`.
  - Concurrency locking (`flock`), private `mktemp -d` download directory with signal/exit cleanup traps.
  - Debian version comparison (`dpkg --compare-versions`) with 3-segment vs 4-segment API build handling and downgrade protection.
  - HTTPS-only allowlisted vendor URL validation, redirect re-validation, and conditional CDN path normalization.
  - Package integrity and metadata checks (`Content-Length`, vendor `sha256hash` when provided, optional `x-cos-meta-md5` transport check, `dpkg-deb -f/-c`).
  - Safe `/proc`-based running process detection and `/opt` filesystem state auditing.
  - Conditional post-install handling for path normalization, `chrome-sandbox` permissions, CLI wrappers, `.desktop` entry, icon pixmap, and caches.
  - Manual recovery guidance without claiming automatic rollback.
- `tests/test-update-workbuddy.sh`: Non-destructive automated test suite covering CLI parsing, version comparisons, API/JSON/network failures, CDN normalization, URL rejection, `.deb` validation, cleanup traps, locking, dry-run, missing app, downgrade blocking, filesystem states, and running process detection.

### Changed
- Updated `README.md`, `tutorial-install-workbuddy-ubuntu-en.md`, and `tutorial-install-workbuddy-ubuntu-id.md` with updater installation, CLI reference, dependencies, compatibility matrix, safety mechanisms, known limitations, recovery steps, and updater uninstallation.

## Initial Guides (`docs/initial-guides`)

- Preserved upstream English and Indonesian Ubuntu installation guides forked from [pahmi-mf/install-workbuddy-ubuntu](https://github.com/pahmi-mf/install-workbuddy-ubuntu).
