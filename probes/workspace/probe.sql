\ir setup.sql
\echo '-- borrowed text in, palloced text out; a child context is deleted once'
SELECT greet('Ann'), length(greet(repeat('x', 100000))), child('AB'), deletes_n();
\echo '-- the same with a compressed value from a table'
CREATE TEMP TABLE t(v text); INSERT INTO t VALUES (repeat('abc', 200000));
SELECT pg_column_size(v) < 100000 AS compressed, length(greet(v)), child(v) FROM t;
\echo '-- recovered inside a subtransaction: an error, a nested trap, a nested error (777 = caught)'
SELECT guarded('select 1/0'), guarded('select trap(99)'), guarded('select run(''select 1/0'')');
\echo '-- nested SPI that succeeds'
SELECT guarded('select * from generate_series(1,5)'), run('select trap(1)');
\set VERBOSITY sqlstate
\echo '-- swallowed without a subtransaction: the error is raised anyway'
SELECT swallow('select 1');
SELECT swallow('select 1/0');
\echo '-- through two extension functions: the original SQLSTATE, message and location'
\set VERBOSITY verbose
SELECT run('select run(''select 1/0'')');
SELECT run('select trap(99)');
\set VERBOSITY terse
\echo '-- 20,000 caught errors leave no context behind'
DO $$ DECLARE c int := 0; BEGIN FOR i IN 1..20000 LOOP BEGIN PERFORM run('select 1/0'); EXCEPTION WHEN OTHERS THEN c := c + 1; END; END LOOP; RAISE NOTICE 'caught %', c; END $$;
SELECT count(*) AS stray FROM pg_backend_memory_contexts WHERE name IN ('child', 'pgood error');
SELECT 'alive', greet('still');
