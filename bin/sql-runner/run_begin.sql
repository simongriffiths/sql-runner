set echo off
-- sql-runner run_begin script (run-sql v2 spec, Section 8).
-- Declares the bind variables that step.sql keeps its state in: the nesting depth, and one line
-- per open step for its path and begin time. Declaring them makes no database call.
set timing off
variable sr_depth number
variable sr_paths varchar2(32767)
variable sr_begins varchar2(32767)
set timing on
set echo ¬_sr_echo.
