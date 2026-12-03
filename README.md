<div align="center">

# pullguard

**Stop committing on a stale branch.**
A tiny Git guard that warns you before you commit on a branch that is behind its upstream.

[![CI](https://img.shields.io/github/actions/workflow/status/shellhaki/pullguard/ci.yml?branch=main&style=for-the-badge&label=CI&color=22c55e)](https://github.com/shellhaki/pullguard/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/shellhaki/pullguard?style=for-the-badge&color=6366f1)](https://github.com/shellhaki/pullguard/releases/latest)
[![Zig](https://img.shields.io/badge/Zig-0.17.1-f7a41d?style=for-the-badge&logo=zig&logoColor=white)](https://ziglang.org)
[![License](https://img.shields.io/badge/license-MIT-0ea5e9?style=for-the-badge)](LICENSE)

![Linux](https://img.shields.io/badge/Linux-x86__64%20%7C%20aarch64-fcc624?style=flat-square&logo=linux&logoColor=black)
![macOS](https://img.shields.io/badge/macOS-x86__64%20%7C%20arm64-a855f7?style=flat-square&logo=apple&logoColor=white)
![Windows](https://img.shields.io/badge/Windows-x86__64-0078d4?style=flat-square&logo=windows&logoColor=white)
![Termux](https://img.shields.io/badge/Termux-aarch64-10b981?style=flat-square&logo=android&logoColor=white)

</div>

---

## How it works

pullguard is a single static binary written in Zig that sits in your `pre-commit` hook. Every time you commit, it does a quick, bounded `git fetch` (5 seconds, never prompts for credentials), counts how many commits your branch is behind its upstream, and if the answer is more than zero it shows you what is incoming and asks `Commit anyway? [y/N]`. Saying no (or just pressing Enter) stops the commit so you can pull first instead of untangling a conflict later. It installs per repository or once for every repository through `core.hooksPath`, and in both modes your existing hooks keep running exactly as before.

---

## Install

### Linux, macOS and Termux

```sh
curl -fsSL https://raw.githubusercontent.com/shellhaki/pullguard/main/scripts/install.sh | sh
```

The script picks the right binary for your OS and CPU, verifies its SHA-256 checksum and installs it to `~/.local/bin` (or `$PREFIX/bin` on Termux).

### Windows (PowerShell)

```powershell
irm https://raw.githubusercontent.com/shellhaki/pullguard/main/scripts/install.ps1 | iex
```

Installs to `%LOCALAPPDATA%\pullguard\bin` and adds it to your user `PATH`.

### Options

| Variable | Default | Effect |
| --- | --- | --- |
| `PULLGUARD_VERSION` | `latest` | Install a specific tag, such as `v0.1.0` |
| `PULLGUARD_INSTALL_DIR` | `~/.local/bin` | Where the binary goes |

### From source

Requires [Zig 0.17.1](https://ziglang.org/download/) and Git 2.31 or newer.

```sh
git clone https://github.com/shellhaki/pullguard
cd pullguard
zig build -Doptimize=ReleaseSafe
cp zig-out/bin/pullguard ~/.local/bin/
```

Prebuilt binaries for every platform are also on the [releases page](https://github.com/shellhaki/pullguard/releases/latest).

---

## Usage

### Turn it on

```sh
pullguard init --global   # every repository, once
pullguard init            # or just the repository you are in
```

That is it. Commit as usual. When your branch is behind, you will see:

```text
pullguard: main is 3 commits behind origin/main.
    9f2c1ab Fix login redirect
    41d07e3 Bump dependencies
    c88a0b2 Add rate limiting
Commit anyway? [y/N]
```

Answer `y` to commit anyway. Anything else aborts the commit, so you can run `git pull --rebase` and try again.

### Commands

| Command | What it does |
| --- | --- |
| `pullguard init` | Sets up the guard in the current repository |
| `pullguard init --global` | Covers every repository through a global hook and `core.hooksPath` |
| `pullguard uninstall` | Removes it from the current repository and puts back your original hook |
| `pullguard uninstall --global` | Removes the global setup and restores your previous `core.hooksPath` |
| `pullguard check` | Runs the check; the hook calls this for you |
| `pullguard version` | Prints the version |

### Skipping the check

| When | How |
| --- | --- |
| Once | `git commit --no-verify` |
| For a shell session | `export PULLGUARD_SKIP=1` |
| Offline on purpose | `export PULLGUARD_NO_FETCH=1` compares with the last known remote state |

### Configuration

| Variable | Default | Effect |
| --- | --- | --- |
| `PULLGUARD_FETCH_TIMEOUT` | `5` | Fetch timeout in seconds |
| `PULLGUARD_HOME` | `~/.config/pullguard` | Where the global hooks live (`$XDG_CONFIG_HOME/pullguard` when set) |
| `NO_COLOR` | unset | Plain, uncoloured output |

### What it deliberately does not do

pullguard never pulls, merges or rebases for you, and it does not resolve conflicts. It also cannot stop someone else pushing between your commit and your push; it only makes sure you start from an up-to-date branch.

---

## Architecture

### The check

Every commit runs through the same short pipeline. Anything that makes "behind" meaningless passes silently, so pullguard stays invisible until it has something useful to say.

```mermaid
flowchart TD
    A([git commit]) --> B{On a branch with<br/>an upstream?}
    B -- "no: detached HEAD,<br/>no upstream, merging" --> P([Commit continues])
    B -- yes --> C[Fetch the upstream<br/>5 s timeout, no prompts]
    C -- "offline or timed out" --> W[Warn and use the<br/>last known remote state]
    C -- ok --> D{Commits behind?}
    W --> D
    D -- "0" --> H
    D -- "1 or more" --> E[Show the count and up<br/>to 5 incoming commits]
    E --> F{Terminal<br/>available?}
    F -- "no: GUI client, CI" --> X([Blocked, suggests<br/>--no-verify])
    F -- yes --> G{Commit anyway?}
    G -- "N or Enter" --> X2([Aborted])
    G -- y --> H[Run the repository's<br/>own pre-commit hook]
    H --> R([Its exit code decides])

    classDef start fill:#6366f1,stroke:#4338ca,color:#fff
    classDef ok fill:#22c55e,stroke:#15803d,color:#fff
    classDef stop fill:#ef4444,stroke:#b91c1c,color:#fff
    classDef warn fill:#f59e0b,stroke:#b45309,color:#fff
    classDef step fill:#0ea5e9,stroke:#0369a1,color:#fff
    classDef ask fill:#a855f7,stroke:#7e22ce,color:#fff
    class A start
    class P,R ok
    class X,X2 stop
    class W warn
    class C,E,H step
    class B,D,F,G ask
```

A few details that matter in practice:

- **No hanging.** The fetch runs with `GIT_TERMINAL_PROMPT=0`, a no-op askpass, SSH `BatchMode=yes` and a hard timeout. A flaky VPN costs you at most a few seconds, never a stuck terminal.
- **Only the upstream branch is fetched**, not every ref on the remote, so the check stays fast on large repositories.
- **The prompt reads the terminal directly** (`/dev/tty` on Unix, `CONIN$` on Windows), because Git runs hooks with stdin closed.
- **Finishing a merge is never blocked.** When `MERGE_HEAD` exists you are already catching up.

### Two ways to install

```mermaid
flowchart LR
    subgraph Repo ["pullguard init"]
        direction TB
        R1[".git/hooks/pre-commit<br/>(pullguard)"] --> R2[".git/hooks/pre-commit.pullguard-orig<br/>(your original hook)"]
    end
    subgraph Global ["pullguard init --global"]
        direction TB
        G0["core.hooksPath =<br/>~/.config/pullguard/hooks"] --> G1["pre-commit<br/>(pullguard)"]
        G0 --> G2["commit-msg, pre-push, ...<br/>(pass-through scripts)"]
        G1 --> G3["the repository's own<br/>.git/hooks/*"]
        G2 --> G3
    end

    style Repo fill:#eef2ff,stroke:#6366f1,color:#1e1b4b
    style Global fill:#ecfeff,stroke:#0891b2,color:#083344
    classDef pg fill:#6366f1,stroke:#4338ca,color:#fff
    classDef yours fill:#22c55e,stroke:#15803d,color:#fff
    classDef cfg fill:#f59e0b,stroke:#b45309,color:#fff
    classDef shim fill:#0ea5e9,stroke:#0369a1,color:#fff
    class R1,G1 pg
    class R2,G3 yours
    class G0 cfg
    class G2 shim
```

**Per repository**, `init` renames an existing `pre-commit` hook to `pre-commit.pullguard-orig` and installs its own in its place. After the check passes, pullguard runs the original with the same arguments and returns its exit code, so a failing linter still blocks the commit. `uninstall` reverses both steps exactly.

**Globally**, `init --global` points the global `core.hooksPath` at pullguard's own hooks directory. Because that setting hides every repository's `.git/hooks`, the directory also holds a small pass-through script for every hook Git knows about (`commit-msg`, `pre-push`, `post-checkout` and the rest), each of which runs the repository's own hook if there is one. If you already had a global `core.hooksPath`, pullguard tells you, saves it, chains to its hooks instead, and puts it back on `uninstall --global`.

The two modes cooperate rather than collide:

| Situation | Behaviour |
| --- | --- |
| `init` in a repository already covered by the global setup | Says so and changes nothing |
| Both setups active | The check runs once; the inner copy sees `PULLGUARD_ACTIVE` and only chains |
| `init` when someone else owns the global `core.hooksPath` | Refuses, and points you to `init --global`, which keeps those hooks running |
| A repository with its own local `core.hooksPath` (husky and friends) | Git uses the local one; run `pullguard init` there to add the guard |

### Inside the binary

One binary, no dependencies beyond the Zig standard library and the `git` you already have. All Git access goes through the `git` command line, so pullguard behaves exactly like the Git you use every day.

| Module | Responsibility |
| --- | --- |
| `src/main.zig` | Argument parsing, command dispatch and exit codes |
| `src/git.zig` | Running Git commands, parsing their output, and the bounded, prompt-free fetch |
| `src/check.zig` | The check itself, the decision, and running the chained hook |
| `src/prompt.zig` | Coloured messages on stderr and the yes/no question on the terminal |
| `src/init.zig` | Generating hook scripts, per-repository and global install and uninstall, and saved state |

Exit codes are simple: `0` lets the commit through, `1` blocks it, `2` is a usage error, and anything else is the exit code of your own chained hook.

### Platforms

| Platform | Targets | Notes |
| --- | --- | --- |
| Linux | x86_64, aarch64 | Static musl binaries, run on any distribution |
| macOS | x86_64, arm64 | Native binaries for Intel and Apple silicon |
| Windows | x86_64 | Hooks run under Git for Windows' shell; scripts use forward-slash paths. The prompt needs a real console (Windows Terminal, PowerShell, cmd) |
| Termux | aarch64 | Uses the static Linux aarch64 build |

### Testing

`zig build test` runs two suites on Linux, macOS and Windows in CI.

- **Unit tests** sit next to the code: argument parsing, output parsing, hook script generation, shell quoting, path handling and state files.
- **Integration tests** drive the real binary through real `git commit` calls. Each test builds a temporary bare remote and two clones with an isolated `HOME`, so your own Git config is never touched, and checks every promise in this README: silent passes, yes and no answers, offline and hanging remotes, missing terminals, chained hooks that still block, and `init` followed by `uninstall` leaving config and hooks exactly as they were.

```sh
zig build test --summary all
```

---

<div align="center">

[Contributing](CONTRIBUTING.md) · [Changelog](CHANGELOG.md) · [Security](SECURITY.md) · [Code of Conduct](CODE_OF_CONDUCT.md)

Released under the [MIT License](LICENSE).

</div>
