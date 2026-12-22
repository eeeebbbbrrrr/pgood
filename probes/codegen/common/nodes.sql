-- The install script as graph nodes, in the author's order. order.awk sorts them. Header: --@ KIND ID : dependencies, separated by ;
--@ operator <->(geo_point, geo_point) : function geo_distance(a geo_point, b geo_point)
CREATE OPERATOR <-> (FUNCTION = geo_distance, LEFTARG = geo_point, RIGHTARG = geo_point, COMMUTATOR = <->);
--@ function geo_distance(a geo_point, b geo_point) : typedef geo_point
CREATE FUNCTION geo_distance(a geo_point, b geo_point) RETURNS float8
IMMUTABLE STRICT PARALLEL SAFE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_distance';
--@ function geo_label(p geo_point, n int4) : typedef geo_point
CREATE FUNCTION geo_label(p geo_point, n int4) RETURNS text
IMMUTABLE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_label';
--@ function geo_boom(n int4) : 
CREATE FUNCTION geo_boom(n int4) RETURNS int4
IMMUTABLE STRICT PARALLEL SAFE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_boom';
--@ function geo_branch() : 
CREATE FUNCTION geo_branch() RETURNS int4
IMMUTABLE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_branch';
--@ typedef geo_point : typeshell geo_point; function geo_point_in(cstring); function geo_point_out(geo_point)
CREATE TYPE geo_point (INTERNALLENGTH = 16, INPUT = geo_point_in, OUTPUT = geo_point_out, ALIGNMENT = double, STORAGE = plain);
--@ function geo_point_in(cstring) : typeshell geo_point
CREATE FUNCTION geo_point_in(cstring) RETURNS geo_point
IMMUTABLE STRICT PARALLEL SAFE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_point_in';
--@ function geo_point_out(geo_point) : typeshell geo_point
CREATE FUNCTION geo_point_out(geo_point) RETURNS cstring
IMMUTABLE STRICT PARALLEL SAFE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_point_out';
--@ typeshell geo_point
CREATE TYPE geo_point;
--@ opclass geo_point_btree_ops : opfamily geo_point_btree_ops; function geo_point_cmp(a geo_point, b geo_point); operator <(geo_point, geo_point); operator <=(geo_point, geo_point); operator =(geo_point, geo_point); operator >=(geo_point, geo_point); operator >(geo_point, geo_point)
CREATE OPERATOR CLASS geo_point_btree_ops DEFAULT FOR TYPE geo_point USING btree FAMILY geo_point_btree_ops AS
    OPERATOR 1 <, OPERATOR 2 <=, OPERATOR 3 =, OPERATOR 4 >=, OPERATOR 5 >,
    FUNCTION 1 geo_point_cmp(geo_point, geo_point);
--@ opfamily geo_point_btree_ops
CREATE OPERATOR FAMILY geo_point_btree_ops USING btree;
--@ function geo_point_cmp(a geo_point, b geo_point) : typedef geo_point
CREATE FUNCTION geo_point_cmp(a geo_point, b geo_point) RETURNS int4
IMMUTABLE STRICT PARALLEL SAFE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_point_cmp';
--@ function geo_point_lt(a geo_point, b geo_point) : typedef geo_point
CREATE FUNCTION geo_point_lt(a geo_point, b geo_point) RETURNS bool
IMMUTABLE STRICT PARALLEL SAFE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_point_lt';
--@ operator <(geo_point, geo_point) : function geo_point_lt(a geo_point, b geo_point)
CREATE OPERATOR < (FUNCTION = geo_point_lt, LEFTARG = geo_point, RIGHTARG = geo_point,
    COMMUTATOR = >, NEGATOR = >=, RESTRICT = scalarltsel, JOIN = scalarltjoinsel);
--@ function geo_point_le(a geo_point, b geo_point) : typedef geo_point
CREATE FUNCTION geo_point_le(a geo_point, b geo_point) RETURNS bool
IMMUTABLE STRICT PARALLEL SAFE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_point_le';
--@ operator <=(geo_point, geo_point) : function geo_point_le(a geo_point, b geo_point)
CREATE OPERATOR <= (FUNCTION = geo_point_le, LEFTARG = geo_point, RIGHTARG = geo_point,
    COMMUTATOR = >=, NEGATOR = >, RESTRICT = scalarlesel, JOIN = scalarlejoinsel);
--@ function geo_point_eq(a geo_point, b geo_point) : typedef geo_point
CREATE FUNCTION geo_point_eq(a geo_point, b geo_point) RETURNS bool
IMMUTABLE STRICT PARALLEL SAFE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_point_eq';
--@ operator =(geo_point, geo_point) : function geo_point_eq(a geo_point, b geo_point)
CREATE OPERATOR = (FUNCTION = geo_point_eq, LEFTARG = geo_point, RIGHTARG = geo_point,
    COMMUTATOR = =, NEGATOR = <>, RESTRICT = eqsel, JOIN = eqjoinsel, MERGES);
--@ function geo_point_ge(a geo_point, b geo_point) : typedef geo_point
CREATE FUNCTION geo_point_ge(a geo_point, b geo_point) RETURNS bool
IMMUTABLE STRICT PARALLEL SAFE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_point_ge';
--@ operator >=(geo_point, geo_point) : function geo_point_ge(a geo_point, b geo_point)
CREATE OPERATOR >= (FUNCTION = geo_point_ge, LEFTARG = geo_point, RIGHTARG = geo_point,
    COMMUTATOR = <=, NEGATOR = <, RESTRICT = scalargesel, JOIN = scalargejoinsel);
--@ function geo_point_gt(a geo_point, b geo_point) : typedef geo_point
CREATE FUNCTION geo_point_gt(a geo_point, b geo_point) RETURNS bool
IMMUTABLE STRICT PARALLEL SAFE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_point_gt';
--@ operator >(geo_point, geo_point) : function geo_point_gt(a geo_point, b geo_point)
CREATE OPERATOR > (FUNCTION = geo_point_gt, LEFTARG = geo_point, RIGHTARG = geo_point,
    COMMUTATOR = <, NEGATOR = <=, RESTRICT = scalargtsel, JOIN = scalargtjoinsel);
--@ function geo_point_ne(a geo_point, b geo_point) : typedef geo_point
CREATE FUNCTION geo_point_ne(a geo_point, b geo_point) RETURNS bool
IMMUTABLE STRICT PARALLEL SAFE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_point_ne';
--@ operator <>(geo_point, geo_point) : function geo_point_ne(a geo_point, b geo_point)
CREATE OPERATOR <> (FUNCTION = geo_point_ne, LEFTARG = geo_point, RIGHTARG = geo_point,
    COMMUTATOR = <>, NEGATOR = =, RESTRICT = neqsel, JOIN = neqjoinsel);
--@ aggregate geo_centroid(geo_point) : function geo_centroid_step(state internal, p geo_point); function geo_centroid_finish(state internal)
CREATE AGGREGATE geo_centroid(geo_point) (SFUNC = geo_centroid_step, STYPE = internal, SSPACE = 24,
    FINALFUNC = geo_centroid_finish, PARALLEL = SAFE);
--@ function geo_centroid_step(state internal, p geo_point) : typedef geo_point
CREATE FUNCTION geo_centroid_step(state internal, p geo_point) RETURNS internal
IMMUTABLE PARALLEL SAFE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_centroid_step';
--@ function geo_centroid_finish(state internal) : typedef geo_point
CREATE FUNCTION geo_centroid_finish(state internal) RETURNS geo_point
IMMUTABLE PARALLEL SAFE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_centroid_finish';
