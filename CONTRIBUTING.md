# Contributing to pullguard

Thanks for helping out. Bug reports, platform reports (especially Windows and Termux) and pull requests are all welcome.

## Set up

1. Install [Zig 0.17.1](https://ziglang.org/download/). The version is pinned in `build.zig.zon` because the standard library changes between releases.
2. Install Git 2.31 or newer.
3. Clone the repository and run the tests:

```sh
zig build test --summary all
```

## Useful commands

| Command | What it does |
| --- | --- |
| `zig build` | Builds `zig-out/bin/pullguard` for your machine |
| `zig build run -- check` | Runs the binary with arguments |
| `zig build test-unit` | Unit tests only |
| `zig build test-integration` | Integration tests: real `git commit` calls in temporary repositories |
| `zig build release` | Cross-compiles every release target into `zig-out/release` |
| `zig fmt build.zig src test` | Formats the code |

The integration tests create a bare remote and two clones under `.zig-cache/tmp` with an isolated `HOME`, so your own Git config is never touched.

## Pull requests

- Keep each pull request to one change, with a test that fails without it.
- Run `zig fmt` and `zig build test` before you push. CI runs both on Linux, macOS and Windows.
- Add a line to `CHANGELOG.md` under an `Unreleased` heading.
- Use [Conventional Commits](https://www.conventionalcommits.org/) for commit messages (`fix: ...`, `feat: ...`).

## Releasing

1. Move the `Unreleased` notes in `CHANGELOG.md` under the new version.
2. Bump `version` in `build.zig` and `build.zig.zon`.
3. Tag and push: `git tag v0.2.0 && git push origin v0.2.0`. The release workflow builds, checksums and publishes the binaries.

By contributing you agree that your work is released under the [MIT License](LICENSE) and that you follow the [Code of Conduct](CODE_OF_CONDUCT.md).
