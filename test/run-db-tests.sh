#!/usr/bin/env bash
# Database tests for bin/sql/*.sql. They run only in the saved connection sql_runner_dev, an empty
# schema on roadkitdb kept for these tests. Each test calls one file alone and checks its output.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

CONN=sql_runner_dev
MAPS="$(mktemp -d "${TMPDIR:-/tmp}/sql-runner-db-test.XXXXXX")"
OUT="${MAPS}/out.txt"
trap 'rm -rf "${MAPS}" tmp/guard_.sql' EXIT
FAILS=0
OK='^PL/SQL procedure successfully completed'

# Run one bin/sql file alone, with arguments, and keep what it prints.
run() { sql -S -name "${CONN}" "@bin/sql/$1" "${@:2}" </dev/null >"${OUT}" 2>&1 || true; }

# Run SQL text in the test schema and keep what it prints.
run_text() { printf '%s\nexit\n' "$1" | sql -S -name "${CONN}" >"${OUT}" 2>&1 || true; }

# Pass if the last output has a line matching the pattern (or, with !, has none).
check() {
  local found=no
  grep -Eq -- "$2" "${OUT}" && found=yes
  if [[ "${found}" = "$([[ -z "${3:-}" ]] && echo yes || echo no)" ]]; then
    echo "[PASS] $1"
  else
    echo "[FAIL] $1" && sed 's/^/    /' "${OUT}" && FAILS=$((FAILS + 1))
  fi
}

run check_empty
check "check_empty passes on the empty schema" "${OK}"
if [[ "${FAILS}" -ne 0 ]]; then
  echo "[ERROR] ${CONN} is not empty; not running the other tests" >&2
  exit 1
fi

run session
check "session runs without error" '^(ORA|SP2)-' !

run connect "${CONN}"
check "connect prints one CONNECTED line" '^\[INFO\] CONNECTED SQL_RUNNER_DEV@[^ ]+$'
check "connect warns when the map has no expect_db" '^\[WARN\] no expect_db in config/connections.conf$'

# The connection guard (spec Section 3.6), with maps in a temporary folder.
printf 'dbtest = %s\n' "${CONN}" >"${MAPS}/plain.conf"
printf 'dbtest = %s\nexpect_db = nosuchdb\n' "${CONN}" >"${MAPS}/wrong-db.conf"
printf 'dbtest = %s\nexpect_db = roadkitdb\n' "${CONN}" >"${MAPS}/part-db.conf"
printf 'dbtest = %s\nexpect_db = ROADKIT\n' "${CONN}" >"${MAPS}/prefix-db.conf"
printf 'dbtest = %s\nother = nosuch\n' "${CONN}" >"${MAPS}/unknown.conf"

# Run a driver in a session started with /nolog, as the runner does, and keep what it prints.
run_driver() {
  local rc=0
  printf '@bin/sql/session\n%s\nexit success\n' "$2" | SQL_RUNNER_CONFIG="$1" sql -S /nolog >"${OUT}" 2>&1 || rc=$?
  echo "EXIT=${rc}" >>"${OUT}"
}

run_driver "${MAPS}/plain.conf" "@bin/sql/connect ${CONN}
@bin/sql/connect nosuch
prompt AFTER REFUSED CONNECT"
check "a refused name prints GUARD REFUSED" '^\[ERROR\] GUARD REFUSED nosuch: not in '
check "a refused name ends the session before the connect" '^(Unknown connection|AFTER REFUSED)' !
check "a refused name ends the session with failure" '^EXIT=1$'

run_driver "${MAPS}/unknown.conf" "@bin/sql/connect ${CONN}
@bin/sql/connect nosuch
select 'USER=' || user from dual;"
check "connect to an unknown saved connection fails" '^Unknown connection nosuch'
check "a failed connect prints CONNECT FAILED" '^\[ERROR\] CONNECT FAILED$'
check "a failed connect ends the session before the next statement" '^(USER=|SP2-0640)' !
check "a failed connect ends the session with failure" '^EXIT=[1-9]'

run_driver "${MAPS}/wrong-db.conf" "@bin/sql/connect ${CONN}"
check "a wrong expect_db raises ORA-20992" '^ORA-20992: Connected to .*, expected nosuchdb'
check "a wrong expect_db ends the session with failure" '^EXIT=[1-9]'

run_driver "${MAPS}/part-db.conf" "@bin/sql/connect ${CONN}"
check "the name after the last underscore passes in any case" '^\[INFO\] CONNECTED SQL_RUNNER_DEV@[^ ]+$'
check "the name after the last underscore exits with success" '^EXIT=0$'

run_driver "${MAPS}/prefix-db.conf" "@bin/sql/connect ${CONN}"
check "only part of the name after the underscore raises ORA-20992" '^ORA-20992: Connected to .*, expected ROADKIT'

run log BEGIN step_one
check "log prints date, time, BEGIN and name" '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2} BEGIN step_one$'

run check_target "${CONN}"
check "check_target passes for the session user" "${OK}"
run check_target road_kit_dev
check "check_target raises ORA-20992 for another user" '^ORA-20992'
run check_target "${CONN}" nosuchdb
check "check_target raises ORA-20992 for another database" '^ORA-20992'
run check_target "${CONN}" roadkitdb
check "check_target passes for the name after the last underscore in any case" "${OK}"

run_text "create table srt_t (a number);
create or replace package srt_dep as function f return number; end;
/
create or replace package body srt_dep as
  function f return number is n number; begin select max(a) into n from srt_t; return n; end;
end;
/
create or replace package srt_bad as procedure p; end;
/
create or replace package body srt_bad as procedure p is begin nosuch; end; end;
/"

run check_empty
check "check_empty raises ORA-20993 when the schema holds objects" '^ORA-20993'

run check_object '"PACKAGE BODY"' SRT_DEP
check "check_object passes for a valid package body" "${OK}"
run check_object TABLE nosuch
check "check_object raises ORA-20991 for a missing object" '^ORA-20991'
run check_object '"PACKAGE BODY"' SRT_BAD
check "check_object raises ORA-20991 for an invalid object" '^ORA-20991'

run compile_schema
check "compile_schema runs with a body that does not compile" "${OK}"
run check_invalid
check "check_invalid names the invalid body" '^\[ERROR\] INVALID PACKAGE BODY SRT_BAD$'
check "check_invalid prints its USER_ERRORS rows" 'PLS-00201'
check "check_invalid raises ORA-20990" '^ORA-20990'

run_text "drop package srt_bad;
alter table srt_t modify a varchar2(10);
select 'STATUS=' || status from user_objects where object_name = 'SRT_DEP' and object_type = 'PACKAGE BODY';"
check "a table change invalidates the dependent package body" 'STATUS=INVALID'

run compile_schema
run check_object '"PACKAGE BODY"' SRT_DEP
check "compile_schema recompiles the dependent package body" "${OK}"
run check_invalid
check "check_invalid passes when nothing is invalid" "${OK}"

run_text "drop package srt_dep;
drop table srt_t purge;"
run check_empty
check "the schema is empty at the end" "${OK}"

if [[ "${FAILS}" -ne 0 ]]; then
  echo "[ERROR] ${FAILS} database test(s) failed" >&2
  exit 1
fi
echo "[INFO] Database tests passed"
