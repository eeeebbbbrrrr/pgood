# proves: bindings 1.1, 5.1, 7.3: what changes between majors, and which macros of one major are functions in a later one
# needs: blood
. "$PROBES/bindings/common/common.sh"
[ -n "${PG_BINS:-}" ] || PG_BINS=$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null)
# Oldest first.
servers=$(for b in $PG_BINS; do echo "$("$b/pg_config" --version | sed -E 's/[^0-9]*([0-9]+).*/\1/') $b"; done | sort -n)
[ "$(echo "$servers" | wc -l)" -gt 1 ] || skip "needs two or more servers"
generator "$WORK/bindgen"
majors= versions=
while read -r m bin; do
  must bindings "$bin" "$PWD/$m"
  # One "name<TAB>type" per function an author might call, and one line per record that lists its whole layout.
  awk -F'\t' '$1 == "fn" { print $2 "\t" $3 }' "$m/index.txt" | sort > "$m/fns"
  awk -F'\t' '$1 ~ /fn$/ { print $2 "\t" $3 }' "$m/index.txt" | sort > "$m/allfns"
  awk -F'\t' '$1 == "fn" { print $2 "\t" $4 }' "$m/index.txt" | sort > "$m/linkage"
  awk -F'\t' '$1 ~ /fn$/ { print $2 "\t" $5 }' "$m/index.txt" | sort > "$m/homes"
  awk -F'\t' '$1 == "rec" { r = $2; l[r] = $3 } $1 == "field" { split($2, p, "."); l[p[1]] = l[p[1]] " " $2 "@" $3 } END { for (r in l) print r "\t" l[r] }' "$m/index.txt" | sort > "$m/recs"
  awk -F'\t' '$1 == "field" { print $2 }' "$m/index.txt" | sort > "$m/fields"
  for f in fns recs; do cut -f1 "$m/$f" > "$m/$f.names"; done
  sort -u "$m/macros/functions" > "$m/function-macros"
  rm -rf "$m/src" "$m/shims.c" "$m/macros" "$m/facts"*
  majors="$majors $m" versions="$versions $("$bin/pg_config" --version | awk '{ print $2 }')"
done <<< "$servers"

export LC_ALL=C                              # sort, comm and join must agree
for m in $majors; do for f in fns allfns linkage homes recs fields fns.names recs.names function-macros; do sort -u -o "$m/$f" "$m/$f"; done; done
lines() { wc -l | tr -d ' '; }
changed() { join -t "$(printf '\t')" "$1" "$2" | awk -F'\t' '$2 != $3' | lines; }   # names in both whose value differs
common_fields() { awk -F. 'NR == FNR { in_both[$1]; next } $1 in in_both' both "$1/fields"; }

prev=
for m in $majors; do
  if [ -n "$prev" ]; then
    comm -12 "$prev/recs.names" "$m/recs.names" > both
    common_fields "$prev" > a; common_fields "$m" > b
    { echo "$prev to $m: functions removed $(comm -23 "$prev/fns.names" "$m/fns.names" | lines), added $(comm -13 "$prev/fns.names" "$m/fns.names" | lines), type changed $(changed "$prev/fns" "$m/fns"), extern to inline or back $(changed "$prev/linkage" "$m/linkage")"
      echo "$prev to $m: records changed $(changed "$prev/recs" "$m/recs"), fields removed $(comm -23 a b | lines), added $(comm -13 a b | lines)"; } >> got
  fi
  prev=$m
done
everywhere() { cat $(for m in $majors; do echo "$m/$1"; done) | sort | uniq -c | awk -v n="$(echo $majors | wc -w)" '$1 == n' | lines; }
{ echo "in every major: $(for m in $majors; do cut -f1 "$m/allfns"; done | sort | uniq -c | awk -v n="$(echo $majors | wc -w)" '$1 == n' | lines) functions, $(everywhere allfns) with one type; $(everywhere recs.names) records, $(everywhere recs) with one layout"
  echo "functions that moved to another header: $(for m in $majors; do cat "$m/homes"; done | sort -u | cut -f1 | uniq -d | lines)"
  for m in $majors; do
    for n in $majors; do [ "$n" -gt "$m" ] && cut -f1 "$n/allfns"; done | sort -u > later
    [ -s later ] && echo "function-like macros of $m that are functions later: $(comm -12 "$m/function-macros" later | lines) of $(lines < "$m/function-macros")"
    [ "$m" = 15 ] && comm -12 15/function-macros later > borrowed15
  done; } >> got
while read -r l; do note "$l"; done < got

use_server "$(echo "$servers" | tail -1 | cut -d' ' -f2)"
if [ "$versions" = " 15.19 16.15 17.11 18.6 19rc1" ] && reference_build; then same "the numbers are those in the plan" expected got; fi
is "some functions and records are the same in every major" 1 "$(( $(everywhere allfns) > 7000 && $(everywhere recs) > 900 ))"
if [ -f borrowed15 ]; then has "VARATT_IS_EXTENDED is a macro in 15 and a function later" '^VARATT_IS_EXTENDED$' borrowed15; has "so is TupleDescAttr" '^TupleDescAttr$' borrowed15; fi
