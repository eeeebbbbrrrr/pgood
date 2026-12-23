# Helpers for probe.sh files. `probes/run` sources this file, then the probe. See probes/README.md.
# Works with bash 3.2, which is what macOS ships.

ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; shift; [ $# -gt 0 ] && printf '%s\n' "$@" | sed 's/^/     | /' | head -40; return 0; }
note() { echo "note $*"; }                      # a number or fact worth keeping; never affects the result
skip() { echo "skip $*"; exit 0; }

is()    { [ "$2" = "$3" ] && ok "$1" || bad "$1" "want: $2" "got:  $3"; }                      # is LABEL WANT GOT
has()   { grep -qE -- "$2" "$3" && ok "$1" || bad "$1" "not found: $2" "$(tail -20 "$3")"; }   # has LABEL REGEX FILE
lacks() { grep -qE -- "$2" "$3" && bad "$1" "$(grep -E -- "$2" "$3")" || ok "$1"; }            # lacks LABEL REGEX FILE
same()  { local d; d=$(diff "$2" "$3") && ok "$1" || bad "$1" "$d"; }                          # same LABEL WANT_FILE GOT_FILE
runs()  { local l=$1 o; shift; o=$("$@" 2>&1) && ok "$l" || bad "$l" "$o"; }                   # runs LABEL CMD..
must()  { local o; o=$("$@" 2>&1) || { bad "setup: $*" "$o"; exit 1; }; }                      # must CMD..   setup step
# rejects LABEL TEXT CMD..   the command must fail AND say TEXT, so a typo cannot pass for a refusal.
rejects() { local l=$1 w=$2 o; shift 2
  if o=$("$@" 2>&1); then bad "$l" "accepted, wanted: $w"; return; fi
  case $o in *"$w"*) ok "$l ($w)" ;; *) bad "$l" "refused for another reason, wanted: $w" "$o" ;; esac; }

# blood_lib PACKAGE OUT.a [args..]   static library in the current $MODE
# A probe with a C host of its own, which looks at blood_last_trap_code, stays without --host-trap.
blood_lib() { local p=$1 o=$2 h=; shift 2; [ -f pgsys/pgood.c ] || [ -f pgood.c ] && h=--host-trap; must blood build "$p" --emit staticlib $h "--$MODE" -o "$o" "$@"; }

# shim OUT.o SRC.c [args..]   compile C against the current server's headers
shim() { local o=$1; shift; must ${CC:-clang} -w -O2 -fPIC $("$PG_BIN/pg_config" --cppflags) -I"$("$PG_BIN/pg_config" --includedir-server)" -c -o "$o" "$@"; }

# link_so OUT INPUTS..   Set EXPORTS="a b c" to hide every other symbol.
link_so() { local o=$1 s u; shift
  if [ "$OS" = darwin ]; then
    set -- "$@" -bundle -bundle_loader "$PG_BIN/postgres"
    if [ -n "${EXPORTS:-}" ]; then for s in $EXPORTS; do echo "_$s"; done > "$o.exp"; set -- "$@" "-Wl,-exported_symbols_list,$o.exp"; fi
  else
    set -- "$@" -shared -Wl,--gc-sections
    if [ -n "${EXPORTS:-}" ]; then { echo '{ global:'; for s in $EXPORTS; do echo "$s;"; done; echo 'local: *; };'; } > "$o.map"; set -- "$@" "-Wl,--version-script=$o.map"; fi
  fi
  must ${CC:-clang} -o "$o" "$@"
  u=$(missing "$o"); [ -z "$u" ] || { bad "setup: symbols neither Postgres nor libc defines" "$u"; exit 1; }; }
exported() { if [ "$OS" = darwin ]; then nm -gU "$1" | awk '{print substr($3,2)}'; else nm -D --defined-only "$1" | awk '{print $3}'; fi | sort; }
# On Linux a missing symbol links silently, so look for it. macOS's linker already refuses.
missing() { [ "$OS" = darwin ] && return; nm -D --undefined-only "$1" | awk '$1=="U" && $2 !~ /@/ {print $2}' | sort -u > "$1.u"
  nm -D --defined-only "$PG_BIN/postgres" | awk '{print $3}' | sort -u | comm -23 "$1.u" -; }

new_cluster() { chmod 700 "$1"; must "$PG_BIN/initdb" -D "$1" -U postgres --no-sync -A trust --no-locale -E UTF8; }
server_stamp() { ls -lL "$PG_BIN/postgres" | cksum | tr ' ' -; }
# clone FROM TO   copies what is in one directory into another, sharing blocks where the filesystem can
clone() { if [ "$OS" = darwin ]; then cp -Rc "$1/." "$2" 2>/dev/null || cp -R "$1/." "$2"; else cp -R --reflink=auto "$1/." "$2"; fi; }

# pg_up [config lines..]   a new cluster in $WORK/pg, socket only, stopped automatically
pg_up() { local c; PGD=$WORK/pg; rm -rf "$PGD"; once "cluster-$(server_stamp)" new_cluster; mkdir -m 700 "$PGD"; must clone "$MADE" "$PGD"
  { echo "listen_addresses=''"; echo "unix_socket_directories='$WORK'"; echo "fsync=off"; for c in "$@"; do echo "$c"; done; } >> "$PGD/postgresql.conf"
  must "$PG_BIN/pg_ctl" -D "$PGD" -l "$WORK/pg.log" -w start; }
pg_down() { [ -f "${PGD:-/nonexistent}/postmaster.pid" ] && "$PG_BIN/pg_ctl" -D "$PGD" -m "${1:-immediate}" -w stop >/dev/null 2>&1; return 0; }
sql() { "$PG_BIN/psql" -X -At -h "$WORK" -U postgres "$@" postgres 2>&1; }       # sql -c '..'   or   sql -f FILE -v so=..
crashes() { grep -cE 'terminated by signal|PANIC|TRAP:' "$WORK/pg.log"; }        # how many times a backend died
no_crash() { local n; n=$(crashes); [ "$n" = 0 ] && ok "${1:-no backend died}" || bad "${1:-no backend died}" "$(grep -E 'terminated by signal|PANIC|TRAP:' "$WORK/pg.log")"; }
# Line numbers in Postgres's own files move between releases.
plain() { sed -E 's/^psql:[^ ]*: //; s/([a-z_]+\.c):[0-9]+/\1:N/'; }

# once KEY COMMAND..   runs COMMAND DIR for the first test that asks, and sets MADE to DIR for all of them. The others wait.
# KEY must name everything that the result depends on. FRESH=1 makes it anew, for tests of what makes it. DIR keeps its
# name from the start, because generated files refer to it; the file DIR.made says that it is complete.
once() { local key=$1 d; shift; [ -z "${FRESH:-}" ] || key=$key-$$-$RANDOM; d=${PROBE_CACHE:-$WORK/cache}/$key; MADE=$d; [ ! -f "$d.made" ] || return 0
  mkdir -p "${d%/*}"; exec 9>> "$d.lock"; perl -MFcntl=:flock -e 'open my $f, ">>&=", 9 or die; flock $f, LOCK_EX or die'
  if [ ! -f "$d.made" ]; then rm -rf "$d"; mkdir "$d"; "$@" "$d" 9>&- || { bad "setup: $1"; exit 1; }; : > "$d.made"; fi
  exec 9>&-; }
digest() { (cd "$1" && find . -name .blood -prune -o -type f -print | LC_ALL=C sort | tr '\n' '\0' | xargs -0 cksum) | cksum | tr ' ' -; }   # of a directory
