#!/bin/sh
# Installs Aorta for one user, or updates it. It builds everything from source, on this machine.
#   curl -fsSL https://raw.githubusercontent.com/eeeebbbbrrrr/aorta/main/install.sh | sh
#   .. | sh -s -- 0.1.0          that version, a branch or a commit, instead of the latest version
# It writes only to ~/.aorta (or $AORTA_HOME), and ~/.aorta/bin/aorta is the command. Your shell's files stay as they are.
#
# One program comes from elsewhere: Blood is written in Blood, so the Blood that Aorta needs is compiled by a release of the
# Blood project. tool/blood/pin has the checksum of that release, and it is deleted afterwards.
# AORTA_REPOSITORY is another place to get the source from. AORTA_JOBS limits the cores that Blood is built with.
set -eu
main() {
  real=$HOME; home=${AORTA_HOME:-$HOME/.aorta}; bin=$home/bin; repository=${AORTA_REPOSITORY:-https://github.com/eeeebbbbrrrr/aorta.git}
  case $(uname -s)-$(uname -m) in
    Darwin-arm64) host=macos-arm64 ;; Linux-x86_64) host=linux-x86_64 ;; Linux-aarch64) host=linux-arm64 ;;
    *) fail "Aorta does not run on $(uname -s) on $(uname -m). It runs on macOS arm64 and on Linux x86-64 and arm64" ;; esac
  if [ "$(uname -s)" = Linux ]; then
    libc=$(getconf GNU_LIBC_VERSION 2>/dev/null) || fail "Aorta needs glibc, and this system has another C library"
    old=$(printf '%s\n2.34\n' "${libc#glibc }" | sort -V | head -1)
    [ "$old" = 2.34 ] || fail "Aorta needs glibc 2.34 or later (Debian 12, Ubuntu 22.04, RHEL 9), and this system has ${libc#glibc }"
  fi
  if [ "$(uname -s)" = Darwin ] && ! xcode-select -p >/dev/null 2>&1; then fail "this needs Apple's command line tools. Get them with: xcode-select --install"; fi
  missing=; for t in git curl tar bash; do command -v $t >/dev/null || missing="$missing $t"; done
  oldest=19; [ "$(uname -s)" = Linux ] || oldest=17       # as in tool/base/src/clang.blood
  cc=; for c in clang clang-24 clang-23 clang-22 clang-21 clang-20 clang-19; do
    major=$("$c" -dumpversion 2>/dev/null | cut -d. -f1) || major=; [ "${major:-0}" -ge $oldest ] && { cc=$c; break; }; done
  [ -n "$cc" ] || missing="$missing clang-$oldest-or-later"
  [ -z "$missing" ] || fail "this is missing:$missing. What to install: https://github.com/eeeebbbbrrrr/aorta/blob/main/docs/install.md"
  first=yes; [ ! -e "$bin/aorta" ] || first=no

  mkdir -p "$home/releases" "$home/blood" "$bin"; home=$(cd "$home" && pwd -P); bin=$home/bin
  work=$(mktemp -d "$home/.new.XXXXXX"); mkdir "$work/cache"; log=$home/install.log; : > "$log"
  trap 'chmod -R u+w "$work" 2>/dev/null; rm -rf "$work"' EXIT; trap 'exit 1' HUP INT TERM
  # What the build keeps for itself goes away with it. But git goes on using your settings.
  [ -n "${GIT_CONFIG_GLOBAL:-}" ] || [ ! -e "$HOME/.gitconfig" ] || export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
  export GIT_TERMINAL_PROMPT=0 XDG_CACHE_HOME="$work/cache/.cache" XDG_STATE_HOME="$work/cache/.cache" HOME="$work/cache" BLOOD_CC="$cc"
  # Blood compiles for processors with AVX2 unless it is told otherwise.
  if [ $host = linux-x86_64 ] && ! grep -qw avx2 /proc/cpuinfo; then export BLOOD_CPU=generic; fi
  [ -z "${AORTA_JOBS:-}" ] || export BLOOD_JOBS="$AORTA_JOBS"

  want=${1:-}
  case $want in
    '') want=$(git ls-remote --tags --refs "$repository" 'v[0-9]*' 2>>"$log" | sed 's|.*refs/tags/||' | sort -V | tail -1) || failed "cannot reach $repository"; want=${want:-main} ;;
    [0-9]*.[0-9]*.[0-9]*) want=v$want ;; esac
  say "Getting the source of Aorta, $want"
  src=$work/aorta; git init -q "$src"
  git -C "$src" fetch -q --depth 1 "$repository" "$want" 2>>"$log" || failed "there is no $want in $repository"
  git -C "$src" -c advice.detachedHead=false checkout -q FETCH_HEAD
  [ -e "$src/tool/release/place.sh" ] || fail "$want is no version of Aorta that this installer knows"

  . "$src/tool/blood/pin"; blood=$home/blood/$BLOOD_COMMIT
  if [ ! -x "$blood/blood" ]; then
    say "Getting Blood $BLOOD_SEED from the Blood project, which compiles the Blood that Aorta needs"
    name=blood-$BLOOD_SEED-$host.tar.gz; sum=$(eval "echo \$BLOOD_SEED_$(echo $host | tr - _)")
    curl -q -fsSL --proto =https --tlsv1.2 --retry 2 -o "$work/$name" "$BLOOD_SEED_FROM/v$BLOOD_SEED/$name" 2>>"$log" || failed "cannot get $BLOOD_SEED_FROM/v$BLOOD_SEED/$name"
    if command -v sha256sum >/dev/null; then have=$(sha256sum "$work/$name"); else have=$(shasum -a 256 "$work/$name"); fi
    [ "$sum" = "${have%% *}" ] || fail "$name is not the file that Aorta knows: its SHA-256 is ${have%% *} and not $sum. Nothing was installed"
    mkdir "$work/seed"; tar -xzf "$work/$name" -C "$work/seed"; rm "$work/$name"; seed=$(find "$work/seed" -type f -name blood -perm -u+x | head -1)
    say "Building Blood. This takes some minutes, and is not repeated until Aorta needs another Blood"
    SEED=$seed bash "$src/tool/blood/build.sh" "$work/blood" >>"$log" 2>&1 || failed "Blood does not build"
    # Of its source only `verify` is used later.
    mv "$work/blood/src" "$work/source"; mkdir -p "$work/blood/src/pkg"; cp -R "$work/source/pkg/verify" "$work/blood/src/pkg/verify"
    rm -rf "$blood"; mv "$work/blood" "$blood"
  fi
  say "Building Aorta"
  sh "$src/tool/release/place.sh" "$blood" "$work/new" >>"$log" 2>&1 || failed "Aorta does not build"
  version=$(cat "$work/new/VERSION"); to=$home/releases/$version
  "$work/new/bin/aorta" --version >/dev/null 2>>"$log" || failed "aorta does not start on this machine"
  if [ -e "$to" ]; then chmod -R u+w "$to"; rm -rf "$to"; fi
  mv "$work/new" "$to"; ln -sfn "../releases/$version/bin/aorta" "$bin/aorta"; rm -f "$log"
  export HOME="$real"; unset XDG_CACHE_HOME XDG_STATE_HOME BLOOD_CC

  echo "Installed aorta $version: $bin/aorta"
  echo; ready=yes; "$bin/aorta" doctor || ready=no
  case $first$ready:$PATH: in noyes*":$bin:"*) return 0 ;; esac
  echo; echo "Next:"
  case :$PATH: in *":$bin:"*) ;; *) on_path ;; esac
  [ $ready = yes ] || echo "  aorta doctor             once you have installed what is missing above"
  [ $first = yes ] || return 0
  echo "  aorta init 18            builds a Postgres to work with, in about a minute"
  echo "  aorta new my_extension"
}
# How to put it on the PATH, for the shell of whoever runs this.
on_path() {
  case $bin in "$HOME"/*) at="\$HOME${bin#"$HOME"}" ;; *) at=$bin ;; esac
  line="export PATH=\"$at:\$PATH\""
  case ${SHELL:-} in
    */zsh) echo "  echo '$line' >> ~/.zshrc" ;;
    */bash) if [ "$(uname -s)" = Darwin ]; then echo "  echo '$line' >> ~/.bash_profile"; else echo "  echo '$line' >> ~/.bashrc"; fi ;;
    */fish) echo "  fish_add_path $bin"; return 0 ;;
    *) echo "  add $bin to your PATH, for good" ;; esac
  echo "  $line"
}
say() { echo "$*"; echo "== $*" >> "$log"; }
fail() { echo "install.sh: $*" >&2; exit 1; }
failed() { tail -20 "$log" >&2; fail "$*. All of what was printed is in $log"; }
main "$@"     # last, so that a download that broke off does nothing
