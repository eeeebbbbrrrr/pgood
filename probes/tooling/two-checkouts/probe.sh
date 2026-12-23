# proves: R16, T4, T5: two checkouts of one extension build, run, rebuild and test at the same time on one major, each with its own image, cluster, socket and port, and neither sees the other
# needs: blood pg
. "$PROBES/tooling/common/image.sh"
W=$(cd "$WORK" && pwd -P); SFX=$(sed -n 's/^DLSUFFIX = //p' "$(dirname "$("$PG_BIN/pg_config" --pgxs)")/../Makefile.global")
trap 'for f in "$W"/*/data/postmaster.pid; do [ -f "$f" ] && kill -QUIT "$(head -1 "$f")"; done' EXIT

# An instance is named by a hash of the checkout's real path. Everything it owns is under $W/ID.
id() { (cd "$1" && pwd -P) | cksum | cut -d' ' -f1; }
answers() { "$PG_BIN/psql" -X -At -h "$W/$1" -p "$(cat "$W/$1/port")" -U postgres -c "${2:-select who()}" postgres 2>&1; }

# build CHECKOUT IMAGE   builds in the checkout, then replaces the library in the image with a rename: a running
# backend keeps the file it has mapped
build() { cd "$1" || exit; [ -d "$2" ] || image "$PG_BIN" "$2"; eval "$(image_paths "$PG_BIN" "$2")"
  blood_lib who who.a; shim wrap.o wrap.c; EXPORTS="Pg_magic_func pg_finfo_who who" link_so who.so wrap.o who.a
  cp who.so "$IMG_LIB/.who.new"; mv "$IMG_LIB/.who.new" "$IMG_LIB/who$SFX"; cp who.control who--1.sql "$IMG_EXT/"; }

# serve ID IMAGE FIRST_PORT   starts a server on the first free port, on TCP and on a socket
serve() { local d=$W/$1 port=$3 p i; eval "$(image_paths "$PG_BIN" "$2")"; mkdir -p "$d"
  must "$IMG_BIN/initdb" -D "$d/data" -U postgres --no-sync -A trust --no-locale -E UTF8
  while :; do
    "$IMG_BIN/postgres" -D "$d/data" -p "$port" -c listen_addresses="${LISTEN:-localhost}" -c unix_socket_directories="$d" -c fsync=off > "$d/log" 2>&1 & p=$!
    echo "$port" > "$d/port"; i=0; while [ $i -lt 600 ] && kill -0 $p 2>/dev/null && ! answers "$1" 'select 1' > /dev/null; do sleep 0.1; i=$((i+1)); done
    # `localhost` is two addresses. Postgres starts when it gets one of them, so its log decides, not its survival.
    grep -q 'could not bind' "$d/log" || { kill -0 $p 2>/dev/null && return; cat "$d/log"; return 1; }
    kill -INT $p 2>/dev/null; wait $p; port=$((20000 + (port - 20000 + 1) % 8000)); done; }
up() { (build "$1" "$W/$(id "$1")/image") && serve "$(id "$1")" "$W/$(id "$1")/image" $((20000 + $(id "$1") % 8000)); }

mkdir one two; cp -R ext one/ext; cp -R ext two/ext; sed 's/{ 1 }/{ 2 }/' ext/src/who.blood > two/ext/src/who.blood
A=$(id one/ext) B=$(id two/ext)
up one/ext > a.log 2>&1 & a=$!; up two/ext > b.log 2>&1 & b=$!
wait $a && wait $b && ok "both build and start at the same time" || bad "both build and start at the same time" "$(cat a.log b.log)"
pa=$(cat "$W/$A/port") pb=$(cat "$W/$B/port"); note "ports $pa and $pb"
[ "$pa" != "$pb" ] && [ "$pa" -ge 20000 ] && [ "$pa" -le 27999 ] && [ "$pb" -ge 20000 ] && [ "$pb" -le 27999 ] && ok "two ports in 20000 to 27999" || bad "two ports in 20000 to 27999"
is "each has its own data directory and libraries" "$W/$A/data $W/$B/data" "$(answers "$A" 'show data_directory') $(answers "$B" 'show data_directory')"
answers "$A" 'create extension who' > out; answers "$B" 'create extension who' >> out
is "the same name gives each its own code" "1 2" "$(answers "$A") $(answers "$B")"
is "TCP reaches the right one too" "1 2" "$("$PG_BIN/psql" -X -At -h localhost -p $pa -U postgres -c 'select who()' postgres) $("$PG_BIN/psql" -X -At -h localhost -p $pb -U postgres -c 'select who()' postgres)"

# One tests in a loop while two edits, rebuilds, reinstalls and tests.
(n=0; while [ ! -e stop ] || [ $n -lt 20 ]; do answers "$A" 'create temp table t as select who() w; select w from t'; n=$((n+1)); done > a.seen) & a=$!
sed 's/{ 1 }/{ 3 }/' ext/src/who.blood > two/ext/src/who.blood; (build two/ext "$W/$B/image") > b.log 2>&1; is "two sees its edit in a new session" 3 "$(answers "$B")"
touch stop; wait $a; is "one never saw anything but its own answer" "1" "$(sed '/^SELECT/d' a.seen | sort -u)"; note "$(grep -c '^1$' a.seen) test sessions in one during the rebuild"
kill -INT "$(head -1 "$W/$B/data/postmaster.pid")"; i=0; while [ -e "$W/$B/data/postmaster.pid" ] && [ $i -lt 300 ]; do sleep 0.1; i=$((i+1)); done
is "stopping two leaves one running" 1 "$(answers "$A")"

# A taken port: the next instance that wants it moves on.
serve third "$W/$A/image" "$pa"; [ "$(cat "$W/third/port")" != "$pa" ] && ok "a taken port is stepped over" || bad "a taken port is stepped over"
is "and the first is still the one on it" "$W/$A/data" "$(answers "$A" 'show data_directory')"
LISTEN=127.0.0.1 serve fourth "$W/$A/image" $((pa > 26000 ? 20100 : pa + 900)); serve fifth "$W/$A/image" "$(cat "$W/fourth/port")"
[ "$(cat "$W/fifth/port")" != "$(cat "$W/fourth/port")" ] && ok "so is one taken on 127.0.0.1 only" || bad "so is one taken on 127.0.0.1 only"

# Control: the same two checkouts installing into one shared place, as writing to the Postgres install would.
(build one/ext "$W/shared/image") > c.log 2>&1; serve shared "$W/shared/image" $((pa > 27000 ? 20000 : pa + 500)); answers shared 'create extension who' > out
is "control: a shared install starts with one's code" 1 "$(answers shared)"
(build two/ext "$W/shared/image") > c.log 2>&1; is "control: and two's build replaces it" 3 "$(answers shared)"
