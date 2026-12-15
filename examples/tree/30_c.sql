-- Example leaf: the database time in UTC.
select to_char(systimestamp at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.FF3"Z"') as utc_now from dual;
