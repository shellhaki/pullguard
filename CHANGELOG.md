# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/).

## [0.1.0] - 2026-12-03

### Added

- `pullguard check`: warns when the current branch is behind its upstream, lists up to 5 incoming commits and asks `Commit anyway? [y/N]`.
- Bounded fetch (5 seconds by default) with no credential prompts; falls back to the last known remote state when offline.
- Blocks the commit when there is no terminal to ask, and points to `git commit --no-verify`.
- `pullguard init` and `pullguard uninstall` for one repository, keeping and chaining to an existing `pre-commit` hook.
- `pullguard init --global` and `pullguard uninstall --global` through `core.hooksPath`, with pass-through scripts so every other repository hook keeps working, and restore of a previous global `core.hooksPath`.
- Static release binaries for Linux (x86_64, aarch64), macOS (x86_64, aarch64) and Windows (x86_64); the Linux aarch64 build runs on Termux.
- Install scripts for Unix shells and PowerShell.

[0.1.0]: https://github.com/shellhaki/pullguard/releases/tag/v0.1.0
