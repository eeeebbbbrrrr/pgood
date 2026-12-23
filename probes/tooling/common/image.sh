# image PG_BIN OUT   A private copy of a Postgres install: real programs, links to everything else, and real
# directories, so that files can be added to it without touching the install (06, section 5.4). Sets IMG_BIN, IMG_LIB
# and IMG_EXT; image_paths prints the same assignments without making anything. Postgres finds its files relative to
# its own program, so the image keeps the relative layout of bin, lib and share, which Debian splits between /usr/lib
# and /usr/share.
image_paths() { local bin lib share root
  bin=$("$1/pg_config" --bindir); lib=$("$1/pg_config" --pkglibdir); share=$("$1/pg_config" --sharedir)
  root=$bin; while case "$lib/" in "$root"/*) case "$share/" in "$root"/*) false ;; *) true ;; esac ;; *) true ;; esac; do root=$(dirname "$root"); done
  echo "ROOT='$root' IMG_BIN='$2${bin#"$root"}' IMG_LIB='$2${lib#"$root"}' IMG_EXT='$2${share#"$root"}/extension'"; }

image() { local bin lib share root d s f to files
  bin=$("$1/pg_config" --bindir); lib=$("$1/pg_config" --pkglibdir); share=$("$1/pg_config" --sharedir)
  eval "$(image_paths "$1" "$2")"; root=$ROOT
  mkdir -p "$IMG_BIN"; cp "$bin/postgres" "$bin/initdb" "$bin/pg_ctl" "$IMG_BIN"
  for d in "$lib" "$share"; do
    (cd "$d" && find . -type d ! -path '*/bitcode*' ! -path '*/pgxs*') | while read -r s; do
      to=$2${d#"$root"}/$s; mkdir -p "$to"; files=()
      for f in "$d/$s"/*; do if [ -f "$f" ]; then files+=("$f"); fi; done
      [ ${#files[@]} = 0 ] || ln -s "${files[@]}" "$to/"; done; done; }
