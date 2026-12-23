-- Each trap leaves the subtransaction that Blood opened. PL/pgSQL must still roll back its own.
\ir setup.sql
CREATE TEMP TABLE s(i int);
DO $$ DECLARE c int := 0; BEGIN FOR i IN 1..:n LOOP BEGIN INSERT INTO s VALUES (i); PERFORM trap(99); EXCEPTION WHEN internal_error THEN c := c + 1; END; END LOOP; RAISE NOTICE 'caught %, transaction depth %', c, nest_level(); END $$;
SELECT count(*) AS rows_kept FROM s;
SELECT 'alive', greet('still');
