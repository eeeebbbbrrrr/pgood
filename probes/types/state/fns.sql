create function grid(int) returns table(n int, t text) as :'so' language c strict;
create function seen_step(internal, text) returns internal as :'so' language c;
create function seen_final(internal) returns bigint as :'so' language c;
create aggregate seen(text) (sfunc = seen_step, stype = internal, finalfunc = seen_final);
create function fib(int) returns setof bigint as :'so' language c strict;
create function states() returns text as :'so' language c;
create function stop_dropping() returns void as :'so' language c;
