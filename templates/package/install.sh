#!/bin/sh
# Installs the extension beside this file into a Postgres MAJOR on this machine:
#   sudo ./install.sh                      into the one that is found
#   sudo ./install.sh /path/to/pg_config   into that one
#   sudo ./install.sh --remove [..]        takes away again the files that are as this package brought them, so not
#                                          those of another version; run DROP EXTENSION in every database first
set -eu
major=MAJOR oldest=OLDEST; cd "$(dirname "$0")"
remove=''; if [ "${1:-}" = --remove ]; then remove=1; shift; fi
lib='' share=''
for c in "${1:-}" "$(command -v pg_config || true)" /usr/lib/postgresql/$major/bin/pg_config /usr/pgsql-$major/bin/pg_config; do
  [ -n "$c" ] && [ -x "$c" ] || continue
  has=$("$c" --version) || continue
  case $has in "PostgreSQL $major"[!0-9]*) lib=$("$c" --pkglibdir) share=$("$c" --sharedir); break ;; esac
  [ "$c" != "${1:-}" ] || { echo "$c is not of Postgres $major" >&2; exit 1; }
done
# "PostgreSQL 18.6 (Debian ..)": a minor older than the one that the library needs would refuse to load it.
if [ -n "$lib" ] && [ -z "$remove" ]; then
  minor=${has#*.} minor=${minor%%[!0-9]*}
  [ "${minor:-0}" -ge "${oldest#*.}" ] || { echo "This needs Postgres $oldest or newer, and here is $has. Update Postgres first." >&2; exit 1; }
fi
# Debian and Red Hat have pg_config only in their development packages.
if [ -z "$lib" ] && [ -z "${1:-}" ]; then
  if [ -d /usr/lib/postgresql/$major/lib ]; then lib=/usr/lib/postgresql/$major/lib share=/usr/share/postgresql/$major
  elif [ -d /usr/pgsql-$major/lib ]; then lib=/usr/pgsql-$major/lib share=/usr/pgsql-$major/share; fi
fi
[ -n "$lib" ] || { echo "No Postgres $major found. Name its pg_config: ./install.sh /path/to/pg_config" >&2; exit 1; }

# Each file goes beside its place and is then renamed, so a running server keeps what it has. The control file is last.
put() {
  to=$2/${1##*/}
  if [ -n "$remove" ]; then [ "$(cksum < "$1")" = "$(cksum < "$to" 2>/dev/null)" ] || return 0; rm -f "$to"; else cp "$1" "$to.new"; chmod "$3" "$to.new"; mv -f "$to.new" "$to"; fi
  echo "${remove:+removed }$to"
}
for f in lib/*; do put "$f" "$lib" 755; done
for f in share/extension/*.sql share/extension/*.control; do put "$f" "$share/extension" 644; done
[ -n "$remove" ] || echo "Next, in a database: CREATE EXTENSION NAME"
