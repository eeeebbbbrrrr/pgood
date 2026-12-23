# proves: TYPES-P13: invalid UTF-8 in a borrowed str gives a wrong answer or a trap, and never a read past the end
# needs: blood pg
# modes: dev release
. "$PROBES/types/common/setup.sh"
names='{scalars,words,graphemes,width,trimmed,folded,sliced,formatted}'
q "valid text is read right" "{683,6,6,6,7,1,4,9}" "select array(select text_work(convert_to('café x', 'UTF8'), w) from generate_series(0, 7) w);"
q "a value cut off inside a character: each kind of work ends" "8" "select count(*) from generate_series(0, 7) w where outcome('\\x61f09f', w) in ('answer', 'trap');"
q "20,000 noisy values, each of 8 kinds of work: no backend died" "160000" "select setseed(0.25) \\g /dev/null
select count(outcome(b, w)) from (select noise(1 + (random() * 99)::int, g % 3) b from generate_series(1, 20000) g offset 0) x, generate_series(0, 7) w;"
no_crash
note "work that trapped on invalid text: $(sql -c "select setseed(0.5)" -c "select 'T' || coalesce(string_agg(distinct ('$names'::text[])[w + 1], ' '), 'none') from (select noise(1 + (random() * 99)::int, g % 3) b from generate_series(1, 3000) g offset 0) x, generate_series(0, 7) w where outcome(b, w) = 'trap'" | sed -n 's/^T//p')"
sql -c "select overread('abc')" > over
has "control: reading one byte past the end kills the backend" "server closed the connection" over
