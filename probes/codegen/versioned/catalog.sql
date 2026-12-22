-- What the extension owns, with the columns that matter and no OIDs. 04, section 11.5, step 4.
select l from (select pg_describe_object(classid, objid, objsubid)
  || coalesce(' :: ' || (select concat_ws(' ', prosrc, probin, provolatile, proisstrict, proparallel, prosecdef, procost, prorows, proconfig::text, pg_get_function_arguments(oid), pg_get_function_result(oid)) from pg_proc where classid = 'pg_proc'::regclass and oid = objid), '')
  || coalesce(' :: ' || (select concat_ws(' ', typlen, typbyval, typalign, typstorage, typinput, typoutput, typcategory) from pg_type where classid = 'pg_type'::regclass and oid = objid), '')
from pg_depend
where refclassid = 'pg_extension'::regclass and refobjid = (select oid from pg_extension where extname = 'geo') and deptype = 'e'
) s(l) order by l collate "C";
