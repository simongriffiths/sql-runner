set echo off
-- sql-runner step script (run-sql v2 spec, Sections 9.2 and 9.4).
-- Called as: @¬step. <path relative to the project root>
-- Prints [STEP] BEGIN and [STEP] END lines around the child. Each ends with run=<run id>, which
-- the runner defines as _sr_run, so a line a script prints cannot pass for one. It creates no
-- database object: the depth, paths and begin times are kept in the bind variables that
-- run_begin.sql declares, as stacks of lines, because a nested step call overwrites the
-- positional parameter ¬1.
-- The lines are printed with dbms_output, so they need the session's serveroutput. It is not set
-- again here: on quoratedb each `set serveroutput on` took about 0.25 s, and it ran twice a step.
-- set echo off comes first, so that with --log-level debug only that line of this file is echoed.
set termout on
set feedback off
set timing off
set verify off
declare
    l_now  varchar2(30) := to_char(systimestamp at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.FF3"Z"');
    l_path varchar2(4000) := q'{¬1.}';
begin
    :sr_depth := nvl(:sr_depth, 0) + 1;
    :sr_paths := :sr_paths || chr(10) || l_path;
    :sr_begins := :sr_begins || chr(10) || l_now;
    dbms_output.put_line('[STEP] BEGIN ' || l_path || ' ' || l_now || ' depth=' || :sr_depth
                         || ' run=¬_sr_run.');
end;
/
set feedback on
set timing on
set verify on
set echo ¬_sr_echo.
@¬1.
set echo off
set define ¬
whenever oserror exit failure rollback
whenever sqlerror exit failure rollback
set termout on
set feedback off
set timing off
set verify off
declare
    l_now     varchar2(30) := to_char(systimestamp at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.FF3"Z"');
    l_ts      timestamp := to_timestamp(l_now, 'YYYY-MM-DD"T"HH24:MI:SS.FF3"Z"');
    l_pi      pls_integer := instr(:sr_paths, chr(10), -1);
    l_bi      pls_integer := instr(:sr_begins, chr(10), -1);
    l_path    varchar2(4000) := substr(:sr_paths, l_pi + 1);
    l_begin   timestamp := to_timestamp(substr(:sr_begins, l_bi + 1), 'YYYY-MM-DD"T"HH24:MI:SS.FF3"Z"');
    l_elapsed interval day(9) to second(3) := l_ts - l_begin;
    l_seconds number := extract(day from l_elapsed) * 86400 + extract(hour from l_elapsed) * 3600
                        + extract(minute from l_elapsed) * 60 + extract(second from l_elapsed);
begin
    dbms_output.put_line('[STEP] END ' || l_path || ' ' || l_now || ' depth=' || :sr_depth
                         || ' elapsed=' || to_char(l_seconds, 'FM999999990.000') || 's new_invalid=skipped'
                         || ' run=¬_sr_run.');
    :sr_paths := substr(:sr_paths, 1, l_pi - 1);
    :sr_begins := substr(:sr_begins, 1, l_bi - 1);
    :sr_depth := :sr_depth - 1;
end;
/
set feedback on
set timing on
set verify on
set echo ¬_sr_echo.
