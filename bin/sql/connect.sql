set feedback off timing off
set define on verify off
host cd "&_PWD"; rm -f "tmp/guard_$SQL_RUNNER_RUN_ID.sql"; bin/sql/guard.sh &1
@tmp/guard_$SQL_RUNNER_RUN_ID.sql
define next = bin/sql/abort
disconnect
connect -name &1
set termout off
column connected new_value connected
column next new_value next
select user || '@' || sys_context('userenv', 'db_name') connected, 'bin/sql/connected' next from dual;
set termout on
@&next
begin
    if upper(sys_context('userenv', 'db_name')) <> upper('&expect_db') and upper(sys_context('userenv', 'db_name')) not like '%\_' || upper('&expect_db') escape '\' then
        raise_application_error(-20992, 'Connected to ' || sys_context('userenv', 'db_name') || ', expected &expect_db');
    end if;
end;
/
alter session disable parallel dml;
prompt [INFO] CONNECTED &connected
set define off verify on feedback on timing on
