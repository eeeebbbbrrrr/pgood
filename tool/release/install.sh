#!/bin/sh
# Installs Aorta for one user, or updates it.
#   curl -fsSL https://github.com/eeeebbbbrrrr/aorta/releases/latest/download/install.sh | sh
#   .. | sh -s -- 0.1.0          that release instead of the latest
# It writes only to ~/.aorta (or $AORTA_HOME) and makes one link, ~/.local/bin/aorta (or in $AORTA_BIN).
# AORTA_FROM is a directory or an address to get the archive from, in place of GitHub.
set -eu
main() {
  home=${AORTA_HOME:-$HOME/.aorta}; bin=${AORTA_BIN:-$HOME/.local/bin}; site=https://github.com/eeeebbbbrrrr/aorta/releases
  case $(uname -s)-$(uname -m) in
    Darwin-arm64) host=macos-arm64 ;; Linux-x86_64) host=linux-x86_64 ;; Linux-aarch64) host=linux-arm64 ;;
    *) fail "there is no Aorta for $(uname -s) on $(uname -m). It runs on macOS arm64 and on Linux x86-64 and arm64" ;; esac
  if [ "$(uname -s)" = Linux ]; then
    libc=$(getconf GNU_LIBC_VERSION 2>/dev/null) || fail "Aorta needs glibc, and this system has another C library"
    old=$(printf '%s\n2.34\n' "${libc#glibc }" | sort -V | head -1)
    [ "$old" = 2.34 ] || fail "Aorta needs glibc 2.34 or later (Debian 12, Ubuntu 22.04, RHEL 9), and this system has ${libc#glibc }"
  fi
  version=${1:-}; version=${version#v}
  if [ -z "$version" ] && [ -z "${AORTA_FROM:-}" ]; then
    version=$(curl -q -fsSLI --proto =https --tlsv1.2 -o /dev/null -w '%{url_effective}' "$site/latest") && version=${version##*/v}
  fi
  case $version in *[!0-9A-Za-z.-]*|'') fail "which release? Write its number, such as: sh install.sh 0.1.0" ;; esac
  name=aorta-$version-$host; from=${AORTA_FROM:-$site/download/v$version}; to=$home/releases/$version

  mkdir -p "$home/releases" "$bin"; work=$(mktemp -d "$home/releases/.new.XXXXXX"); trap 'chmod -R u+w "$work" 2>/dev/null; rm -rf "$work"' EXIT; trap 'exit 1' HUP INT TERM
  echo "Getting $name"
  get "$from/$name.tar.gz.sha256" "$work/sum"; get "$from/$name.tar.gz" "$work/$name.tar.gz"
  want=$(cut -d' ' -f1 "$work/sum")
  if command -v sha256sum >/dev/null; then have=$(sha256sum "$work/$name.tar.gz"); else have=$(shasum -a 256 "$work/$name.tar.gz"); fi
  [ "$want" = "${have%% *}" ] || fail "$name.tar.gz is damaged: its SHA-256 is ${have%% *} and not $want. Nothing was installed"
  tar -xzf "$work/$name.tar.gz" -C "$work"
  "$work/$name/bin/aorta" --version >/dev/null || fail "aorta does not start on this machine"
  if [ -e "$to" ]; then chmod -R u+w "$to"; rm -rf "$to"; fi
  mv "$work/$name" "$to"; ln -sf "$to/bin/aorta" "$bin/aorta"

  echo "Installed aorta $version: $bin/aorta"
  case :$PATH: in *":$bin:"*) ;; *) echo "$bin is not on your PATH. Add it: export PATH=\"$bin:\$PATH\"" ;; esac
  echo; "$bin/aorta" doctor || { echo; echo "Once that is there: aorta doctor"; return 0; }
  echo
  echo "Next: aorta init 18, which builds a Postgres to work with, then: aorta new my_extension"
}
fail() { echo "install.sh: $*" >&2; exit 1; }
get() {
  case $1 in
    https://*) curl -q -fsSL --proto =https --tlsv1.2 --retry 2 -o "$2" "$1" || fail "cannot get $1" ;;
    *) cp "$1" "$2" || fail "cannot read $1" ;; esac
}
main "$@"     # last, so that a download that broke off does nothing
