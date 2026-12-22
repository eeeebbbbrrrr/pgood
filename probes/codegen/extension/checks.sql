\set ON_ERROR_STOP 0
\set VERBOSITY verbose
create extension geo;
select '0,0'::geo_point <-> '3,4' as distance, geo_label('1,2', 7), geo_label(null, 8);
select geo_label('1,2', null);
select 'nope'::geo_point;
select geo_boom(1), geo_boom(0);
select geo_boom(9);
select geo_boom(1) as still_here;
create table t as select (i % 10 || ',' || i)::geo_point as p from generate_series(1, 2000) i;
create index t_p_idx on t (p);
analyze t;
set enable_seqscan = off;
explain (costs off) select * from t where p = '3,13';
select * from t where p = '3,13';
select count(*) as ordered from (select p, lag(p) over (order by p) as q from t) s where q > p;
select geo_centroid(p) from t;
select geo_centroid(p) is null as empty_group from t where false;
select geo_centroid(p) from (values ('1,1'::geo_point), (null), ('3,3')) v(p);
set enable_hashjoin = off;
set enable_nestloop = off;
explain (costs off) select count(*) from t a join t b using (p);
select count(*) from t a join t b using (p);
select 'NaN,1'::geo_point = 'NaN,1' as nan_equal, 'NaN,1'::geo_point > 'inf,1' as nan_last;
-- an old declaration with too few arguments
create function short(geo_point) returns float8 language c as '$libdir/geo', 'geo_distance';
select short('1,1');
create function old_area(geo_point) returns float8 language c as '$libdir/geo', 'geo_old_area';
select old_area('1,1');
-- the step function called as if it were an ordinary function
create function step_outside(int, geo_point) returns void language c as '$libdir/geo', 'geo_centroid_step';
select step_outside(1, '1,1');
-- every operator has a function, and every operator class is valid
select count(*) as shell_operators from pg_operator where oprcode = 0;
select opcname, amvalidate(oid) from pg_opclass where opcname like 'geo%';
drop function short, old_area, step_outside;
drop table t;
drop extension geo;
select (select count(*) from pg_proc where proname like 'geo%') + (select count(*) from pg_type where typname like 'geo%') + (select count(*) from pg_opfamily where opfname like 'geo%') as left_behind;
