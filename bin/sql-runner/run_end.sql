set echo off
-- sql-runner run_end script (run-sql v2 spec, Section 8).
-- Prints [RUN] END with the UTC time and run=<run id>. The runner fails any run whose log has no
-- such line for its own run id.
set termout on
set feedback off
set timing off
set verify off
set serveroutput on size unlimited
begin
    dbms_output.put_line('[RUN] END ' || to_char(systimestamp at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.FF3"Z"')
                         || ' run=¬_sr_run.');
end;
/
set feedback on
set timing on
set verify on
set echo ¬_sr_echo.
