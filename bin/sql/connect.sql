set feedback off timing off
set define on verify off
connect -name &1
alter session disable parallel dml;
set termout off
column connected new_value connected
select user || '@' || sys_context('userenv', 'db_name') connected from dual;
set termout on
prompt [INFO] CONNECTED &connected
set define off verify on feedback on timing on
