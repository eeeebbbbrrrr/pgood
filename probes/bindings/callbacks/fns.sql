create function set_mode(int) returns void language c as :'so';
create function calls() returns bigint language c as :'so';
create function inside() returns int language c as :'so';
create function am_handler(internal) returns index_am_handler language c as :'so';
