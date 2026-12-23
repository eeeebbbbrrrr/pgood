\set VERBOSITY verbose
CREATE FUNCTION columns(oid) RETURNS int LANGUAGE c STRICT AS :'so';
CREATE FUNCTION nodes() RETURNS bool LANGUAGE c STRICT AS :'so';
SELECT columns('pg_class'::regclass) = (SELECT relnatts FROM pg_class WHERE oid = 'pg_class'::regclass) AS columns_match;
SELECT columns(1);
SELECT columns('pg_type'::regclass) = (SELECT relnatts FROM pg_class WHERE oid = 'pg_type'::regclass) AS after_an_error;
SELECT nodes();
