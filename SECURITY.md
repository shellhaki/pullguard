# Security Policy

## Supported versions

Only the latest release receives fixes.

## Reporting a vulnerability

Please do not open a public issue. Report it privately through [GitHub's security advisories](https://github.com/shellhaki/pullguard/security/advisories/new). Include the version, your platform and the steps to reproduce.

You can expect a first reply within 7 days. Once a fix is ready, a release is published and the advisory is made public with credit to you, unless you prefer otherwise.

## Scope

pullguard runs as a Git hook and writes hook scripts into `.git/hooks` or its own hooks directory. Issues worth reporting include anything that lets a repository or remote run unexpected commands through pullguard, or that makes `uninstall` leave hooks or Git config in a changed state.
