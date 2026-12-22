\set VERBOSITY verbose
CREATE FUNCTION pp_add(int, int) RETURNS int AS :'so', 'pp_add' LANGUAGE c STRICT;
CREATE FUNCTION pp_trap(int) RETURNS int AS :'so', 'pp_trap' LANGUAGE c STRICT;
CREATE FUNCTION pp_globals() RETURNS bool AS :'so', 'pp_globals' LANGUAGE c STRICT;
CREATE FUNCTION pp_defers() RETURNS bigint AS :'so', 'pp_defers' LANGUAGE c STRICT;
\echo '-- normal call, globals'
SELECT pp_add(2, 3) AS add, pp_globals() AS globals_match, pp_defers() AS defers;
\echo '-- Postgres ERROR through Blood: expect 22003, and the defer ran'
SELECT pp_add(2147483647, 1);
SELECT pp_defers() AS defers_after_error;
\echo '-- Blood trap: expect XX000, backend alive, defer skipped'
SELECT pg_backend_pid() AS pid \gset
SELECT pp_trap(1) AS in_range;
SELECT pp_defers() AS d0 \gset
SELECT pp_trap(99);
SELECT pp_defers() - :d0 AS defers_run_by_trap, pg_backend_pid() = :pid AS same_backend, pp_add(20, 22) AS still_works;
\echo '-- repeat 20k caught errors and 20k traps in subtransactions'
CREATE FUNCTION loop_err(n int, trap bool) RETURNS int LANGUAGE plpgsql AS $$
DECLARE c int := 0; BEGIN
FOR i IN 1..n LOOP BEGIN
  IF trap THEN PERFORM pp_trap(99); ELSE PERFORM pp_add(2147483647, 1); END IF;
EXCEPTION WHEN OTHERS THEN c := c + 1; END; END LOOP; RETURN c; END $$;
SELECT loop_err(20000, false) AS errors_caught;
SELECT loop_err(20000, true) AS traps_caught;
