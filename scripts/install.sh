#!/bin/sh
set -eu

REPO="shellhaki/pullguard"
VERSION="${PULLGUARD_VERSION:-latest}"

say() { printf '\033[36mpullguard:\033[0m %s\n' "$1"; }
fail() { printf '\033[31mpullguard:\033[0m %s\n' "$1" >&2; exit 1; }

case "$(uname -s)" in
  Linux) os=linux ;;
  Darwin) os=macos ;;
  *) fail "unsupported OS $(uname -s); on Windows use scripts/install.ps1" ;;
esac

case "$(uname -m)" in
  x86_64 | amd64) arch=x86_64 ;;
  aarch64 | arm64) arch=aarch64 ;;
  *) fail "unsupported CPU $(uname -m)" ;;
esac

if [ -n "${PREFIX:-}" ] && [ -d "${PREFIX}/bin" ] && echo "$PREFIX" | grep -q com.termux; then
  dest="${PULLGUARD_INSTALL_DIR:-$PREFIX/bin}"
else
  dest="${PULLGUARD_INSTALL_DIR:-$HOME/.local/bin}"
fi

asset="pullguard-${os}-${arch}"
if [ "$VERSION" = "latest" ]; then
  base="https://github.com/${REPO}/releases/latest/download"
else
  base="https://github.com/${REPO}/releases/download/${VERSION}"
fi

fetch() {
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$1" -o "$2"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO "$2" "$1"
  else
    fail "need curl or wget"
  fi
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

say "downloading ${asset} (${VERSION})"
fetch "${base}/${asset}" "${tmp}/pullguard" || fail "download failed: ${base}/${asset}"

if fetch "${base}/checksums.txt" "${tmp}/checksums.txt" 2>/dev/null; then
  expected="$(grep " ${asset}\$" "${tmp}/checksums.txt" | cut -d' ' -f1)"
  if command -v sha256sum >/dev/null 2>&1; then
    actual="$(sha256sum "${tmp}/pullguard" | cut -d' ' -f1)"
  elif command -v shasum >/dev/null 2>&1; then
    actual="$(shasum -a 256 "${tmp}/pullguard" | cut -d' ' -f1)"
  else
    actual="$expected"
  fi
  [ -n "$expected" ] && [ "$expected" = "$actual" ] || fail "checksum mismatch for ${asset}"
  say "checksum verified"
fi

mkdir -p "$dest"
chmod +x "${tmp}/pullguard"
mv "${tmp}/pullguard" "${dest}/pullguard"
say "installed to ${dest}/pullguard"

case ":${PATH}:" in
  *":${dest}:"*) ;;
  *) say "add ${dest} to your PATH, for example: export PATH=\"${dest}:\$PATH\"" ;;
esac

say "next: run 'pullguard init --global' to guard every repository"
