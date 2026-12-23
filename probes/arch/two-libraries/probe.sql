\set VERBOSITY terse
\set QUIET on
CREATE SCHEMA a; CREATE SCHEMA b;
SET search_path = a; \set so :dir '/a.so'
\ir setup.sql
SET search_path = b; \set so :dir '/b.so'
\ir setup.sql
RESET search_path;
\echo '-- each library counts its own deletes'
SELECT a.child('AB'), b.child('AB'), b.child('AB'), a.deletes_n(), b.deletes_n();
\echo '-- an error, then a trap, three libraries deep, each way: SQLSTATE and message arrive intact'
\set VERBOSITY default
SELECT a.run('select b.run(''select a.run(''''select 1/0'''')'')');
SELECT b.run('select a.run(''select b.trap(99)'')');
SELECT a.run('select b.trap(99)');
\set VERBOSITY terse
\echo '-- 777: one library recovers from an error or trap in the other, or in itself beneath the other'
SELECT a.guarded('select b.run(''select 1/0'')'), b.guarded('select a.trap(99)'), a.guarded('select b.run(''select a.trap(99)'')'),
       a.guarded('select b.guarded(''select a.trap(99)'')') AS inner_recovers;
\echo '-- a trap in one is not remembered by the other'
SELECT a.guarded('select b.trap(99)'), a.run('select b.trap(1)'), b.run('select a.trap(1)');
\echo '-- 4,000 failures, errors and traps in turn, in both directions'
DO $$ DECLARE c int := 0; BEGIN FOR i IN 1..1000 LOOP
  BEGIN PERFORM a.run('select b.run(''select 1/0'')'); EXCEPTION WHEN division_by_zero THEN c := c + 1; END;
  BEGIN PERFORM b.run('select a.run(''select 1/0'')'); EXCEPTION WHEN division_by_zero THEN c := c + 1; END;
  BEGIN PERFORM a.run('select b.trap(99)'); EXCEPTION WHEN internal_error THEN c := c + 1; END;
  BEGIN PERFORM b.run('select a.trap(99)'); EXCEPTION WHEN internal_error THEN c := c + 1; END;
END LOOP; RAISE NOTICE 'caught %', c; END $$;
SELECT count(*) AS stray FROM pg_backend_memory_contexts WHERE name IN ('child', 'pgood error');
SELECT a.greet('a'), b.greet('b'), a.nest_level(), b.nest_level();
