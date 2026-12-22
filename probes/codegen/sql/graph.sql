-- One of each construct in section 7 that 04 emits and the example extension does not use, as graph nodes in reverse order.
--@ custom geo_last : domain percent; enum mood; typedef pair; function same(int4, int4)
CREATE VIEW everything AS SELECT 'a_label'::mood, 50::percent, ROW(1, 'x')::pair, same(1, 1);
--@ operator ===(int4, int4) : function same(int4, int4); schema side
CREATE OPERATOR side.=== (FUNCTION = same, LEFTARG = int4, RIGHTARG = int4, COMMUTATOR = OPERATOR(side.===), HASHES, MERGES, RESTRICT = eqsel, JOIN = eqjoinsel);
--@ operator !!! (int4) : function negate(int4)
CREATE OPERATOR !!! (FUNCTION = negate, RIGHTARG = int4);
--@ aggregate total(int4) : function add(int8, int4); function join_totals(int8, int8); function subtract(int8, int4)
CREATE AGGREGATE total(int4) (SFUNC = add, STYPE = int8, SSPACE = 64, COMBINEFUNC = join_totals, INITCOND = '0', PARALLEL = SAFE,
    MSFUNC = add, MINVFUNC = subtract, MSTYPE = int8, MINITCOND = '0');
--@ function subtract(int8, int4)
CREATE FUNCTION subtract(int8, int4) RETURNS int8 IMMUTABLE STRICT PARALLEL SAFE LANGUAGE internal AS 'int84mi';
--@ function add(int8, int4)
CREATE FUNCTION add(int8, int4) RETURNS int8 IMMUTABLE STRICT PARALLEL SAFE LANGUAGE internal AS 'int84pl';
--@ function join_totals(int8, int8)
CREATE FUNCTION join_totals(int8, int8) RETURNS int8 IMMUTABLE STRICT PARALLEL SAFE LANGUAGE internal AS 'int8pl';
--@ function negate(int4)
CREATE FUNCTION negate(int4) RETURNS int4 IMMUTABLE STRICT LANGUAGE internal AS 'int4um';
--@ function same(int4, int4)
CREATE FUNCTION same(a int4, b int4 DEFAULT 1) RETURNS bool IMMUTABLE STRICT PARALLEL SAFE LEAKPROOF COST 2 LANGUAGE internal AS 'int4eq';
--@ function guarded()
CREATE FUNCTION guarded() RETURNS SETOF int4 STABLE PARALLEL RESTRICTED SECURITY DEFINER SET search_path = @extschema@, pg_temp ROWS 5 LANGUAGE sql AS 'SELECT 1';
--@ function work()
CREATE PROCEDURE work() LANGUAGE sql AS 'SELECT 1';
--@ cast mood_int : enum mood; function mood_int(mood)
CREATE CAST (mood AS int4) WITH FUNCTION mood_int(mood) AS ASSIGNMENT;
--@ cast pair_text : typedef pair
CREATE CAST (pair AS text) WITH INOUT AS IMPLICIT;
--@ function mood_int(mood) : enum mood
CREATE FUNCTION mood_int(mood) RETURNS int4 IMMUTABLE STRICT LANGUAGE sql AS 'SELECT 7';
--@ domain percent
CREATE DOMAIN percent AS int8 NOT NULL CHECK (VALUE <= 100);
--@ enum mood
CREATE TYPE mood AS ENUM ('a_label', 'other');
--@ typedef pair
CREATE TYPE pair AS (a int4, b text);
--@ schema side
CREATE SCHEMA side;
