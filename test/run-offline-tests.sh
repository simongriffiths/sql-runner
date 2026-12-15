#!/usr/bin/env bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/sql-runner-test.XXXXXX")"
trap 'rm -rf "${WORK_DIR}"' EXIT

DB_HISTORY_FILE="${WORK_DIR}/db-history.sqlite" \
  "${PROJECT_ROOT}/bin/db-history-init.sh" --schema-only

DB_HISTORY_FILE="${WORK_DIR}/db-history.sqlite" \
  sqlite3 "${WORK_DIR}/db-history.sqlite" 'select count(*) from runs;' >/dev/null

FIXTURE_ROOT="${WORK_DIR}/fixture-repo"
mkdir -p "${FIXTURE_ROOT}/logs/dev/runs"
cp -R "${PROJECT_ROOT}/bin" "${FIXTURE_ROOT}/bin"
cp "${PROJECT_ROOT}/test/fixtures/logs/dev/runs/20260101_010203_sample_success_123.log" \
  "${FIXTURE_ROOT}/logs/dev/runs/"

(
  cd "${FIXTURE_ROOT}"
  DB_HISTORY_FILE="${WORK_DIR}/fixture-history.sqlite" bin/db-history-init.sh --rebuild >/dev/null
  COUNT="$(DB_HISTORY_FILE="${WORK_DIR}/fixture-history.sqlite" sqlite3 "${WORK_DIR}/fixture-history.sqlite" 'select count(*) from runs;')"
  [[ "${COUNT}" = "1" ]]

  STATUS="$(DB_HISTORY_FILE="${WORK_DIR}/fixture-history.sqlite" sqlite3 "${WORK_DIR}/fixture-history.sqlite" "select status from runs where run_id = '20260101_010203_sample_success_123';")"
  [[ "${STATUS}" = "SUCCESS" ]]

  DB_HISTORY_FILE="${WORK_DIR}/fixture-history.sqlite" bin/db-history-script.sh sample >/dev/null
  DB_HISTORY_FILE="${WORK_DIR}/fixture-history.sqlite" bin/db-history-commit.sh abc1234 >/dev/null
  DB_HISTORY_FILE="${WORK_DIR}/fixture-history.sqlite" bin/db-history-similar.sh "fixture package" >/dev/null
)

# expect_eq <label> <expected> <actual>
expect_eq() {
  if [[ "$2" != "$3" ]]; then
    echo "[FAIL] $1: expected '$2', got '$3'" >&2
    exit 1
  fi
}

# Steps history: every fixture log is indexed. The sample log is from before v2 and has no [STEP]
# lines, so it gives a runs row and no steps rows.
STEPS_ROOT="${WORK_DIR}/steps-repo"
mkdir -p "${STEPS_ROOT}/logs/dev/runs"
cp -R "${PROJECT_ROOT}/bin" "${STEPS_ROOT}/bin"
cp "${PROJECT_ROOT}"/test/fixtures/logs/dev/runs/*.log "${STEPS_ROOT}/logs/dev/runs/"
STEPS_DB="${WORK_DIR}/steps-history.sqlite"
steps_sql() {
  sqlite3 "${STEPS_DB}" "$1"
}
LEAF_RUN=20261215_100000_leaf_success_201
TREE_RUN=20261215_110000_tree_success_202
FAILED_RUN=20261215_120000_tree_failure_203
SAMPLE_RUN=20260101_010203_sample_success_123

DB_HISTORY_FILE="${STEPS_DB}" "${STEPS_ROOT}/bin/db-history-init.sh" --schema-only
expect_eq 'steps table from --schema-only' 1 \
  "$(steps_sql "select count(*) from sqlite_master where type = 'table' and name = 'steps';")"
expect_eq 'steps script index' 1 \
  "$(steps_sql "select count(*) from sqlite_master where type = 'index' and name = 'steps_idx_script';")"

for PASS in 1 2; do
  DB_HISTORY_FILE="${STEPS_DB}" "${STEPS_ROOT}/bin/db-history-init.sh" --rebuild >/dev/null
  expect_eq "runs after rebuild ${PASS}" 4 "$(steps_sql 'select count(*) from runs;')"
  expect_eq "steps after rebuild ${PASS}" 8 "$(steps_sql 'select count(*) from steps;')"
  expect_eq "leaf steps after rebuild ${PASS}" 1 "$(steps_sql "select count(*) from steps where run_id = '${LEAF_RUN}';")"
  expect_eq "tree steps after rebuild ${PASS}" 4 "$(steps_sql "select count(*) from steps where run_id = '${TREE_RUN}';")"
  expect_eq "failed-run steps after rebuild ${PASS}" 3 "$(steps_sql "select count(*) from steps where run_id = '${FAILED_RUN}';")"
  expect_eq "sample steps after rebuild ${PASS}" 0 "$(steps_sql "select count(*) from steps where run_id = '${SAMPLE_RUN}';")"
done
expect_eq 'sample run still indexed' SUCCESS "$(steps_sql "select status from runs where run_id = '${SAMPLE_RUN}';")"

expect_eq 'leaf step' '1|1|tree/10_a.sql|0.25|ok|' \
  "$(steps_sql "select seq, depth, script, elapsed_s, status, new_invalid from steps where run_id = '${LEAF_RUN}';")"
expect_eq 'tree seq, depth and script order' \
  '1|1|tree/00_root.sql 2|2|tree/10_a.sql 3|2|tree/20_b.sql 4|2|tree/30_c.sql' \
  "$(steps_sql "select seq || '|' || depth || '|' || script from steps where run_id = '${TREE_RUN}' order by seq;" | tr '\n' ' ' | sed 's/ $//')"
expect_eq 'tree root times' '2026-12-15T19:15:17.251Z|2026-12-15T19:15:21.001Z|3.75' \
  "$(steps_sql "select began_at, ended_at, elapsed_s from steps where run_id = '${TREE_RUN}' and seq = 1;")"
expect_eq 'tree leaf elapsed' 0.701 \
  "$(steps_sql "select elapsed_s from steps where run_id = '${TREE_RUN}' and script = 'tree/10_a.sql';")"
expect_eq 'tree steps all ok, new_invalid skipped' '4|0|0' \
  "$(steps_sql "select sum(status = 'ok'), sum(new_invalid is not null), sum(purpose is not null) from steps where run_id = '${TREE_RUN}';")"
expect_eq 'failed-run statuses' \
  '1|tree/00_root.sql|failed|| 2|tree/10_a.sql|ok|2026-12-15T12:00:02.125Z|0.625 3|tree/20_b.sql|failed||' \
  "$(steps_sql "select seq, script, status, ended_at, elapsed_s from steps where run_id = '${FAILED_RUN}' order by seq;" | tr '\n' ' ' | sed 's/ $//')"

STEPS_OUT="${WORK_DIR}/steps.out"
DB_HISTORY_FILE="${STEPS_DB}" "${STEPS_ROOT}/bin/db-history-steps.sh" "${TREE_RUN}" >"${STEPS_OUT}"
grep -q '^seq ' "${STEPS_OUT}"
for STEP_SCRIPT in tree/00_root.sql tree/10_a.sql tree/20_b.sql tree/30_c.sql; do
  grep -qF "${STEP_SCRIPT}" "${STEPS_OUT}"
done
grep -qF '  tree/30_c.sql' "${STEPS_OUT}"
expect_eq 'db-history-steps.sh rows' 6 "$(wc -l <"${STEPS_OUT}" | tr -d ' ')"
DB_HISTORY_FILE="${STEPS_DB}" "${STEPS_ROOT}/bin/db-history-steps.sh" 20261215_12 | grep -q failed
DB_HISTORY_FILE="${STEPS_DB}" "${STEPS_ROOT}/bin/db-history-steps.sh" "${SAMPLE_RUN}" | grep -q 'no recorded steps'
set +e
DB_HISTORY_FILE="${STEPS_DB}" "${STEPS_ROOT}/bin/db-history-steps.sh" >/dev/null 2>&1
STEPS_NO_ARG_EXIT=$?
set -e
expect_eq 'db-history-steps.sh with no argument' 2 "${STEPS_NO_ARG_EXIT}"

CONFIG_FILE="${WORK_DIR}/connections.conf"
printf 'dev = saved_dev\n' >"${CONFIG_FILE}"

set +e
SQL_RUNNER_CONFIG="${WORK_DIR}/missing.conf" \
  SQLCL_BIN=/bin/false \
  "${PROJECT_ROOT}/bin/run-sql.sh" --env dev --script examples/verify-connection.sql >/tmp/sql-runner-missing-config.out 2>&1
MISSING_CONFIG_EXIT=$?
set -e
[[ "${MISSING_CONFIG_EXIT}" = "2" ]]
grep -q 'SQL runner config not found' /tmp/sql-runner-missing-config.out

set +e
SQL_RUNNER_CONFIG="${CONFIG_FILE}" \
  SQLCL_BIN=/bin/false \
  "${PROJECT_ROOT}/bin/run-sql.sh" --env missing --script examples/verify-connection.sql >/tmp/sql-runner-missing-env.out 2>&1
MISSING_ENV_EXIT=$?
set -e
[[ "${MISSING_ENV_EXIT}" = "2" ]]
grep -q 'Unknown environment: missing' /tmp/sql-runner-missing-env.out

CONFIG_FILE="${WORK_DIR}/source-repo-connections.conf"
printf 'dev = saved_dev\n' >"${CONFIG_FILE}"

# A fake SQLcl gets the session as its last argument, "@<file>", and reads nothing from stdin. It
# prints "[RUN] END", as run_end.sql does, so a run it ends counts as SUCCESS.
FAKE_SQLCL="${WORK_DIR}/fake-sqlcl.sh"
cat >"${FAKE_SQLCL}" <<'SH'
#!/usr/bin/env bash
echo "SQLcl fake"
echo "[RUN] END 2026-01-01T00:00:00.000Z"
exit 0
SH
chmod +x "${FAKE_SQLCL}"
NON_EXAMPLE_SQL="${WORK_DIR}/non-example.sql"
cat >"${NON_EXAMPLE_SQL}" <<'SQL'
-- INTENT:
-- Purpose: Exercise source-repo guard.
-- Approach: Use an absolute path outside examples.
-- Reason: Project SQL should not write logs into the central source repo.
-- Expected objects:
--   None
-- Risk: Low
-- Prior history checked: Test fixture.
-- END INTENT

select 1 from dual;
SQL

set +e
SQL_RUNNER_CONFIG="${CONFIG_FILE}" \
  SQLCL_BIN=/bin/false \
  "${PROJECT_ROOT}/bin/run-sql.sh" --env dev --script "${NON_EXAMPLE_SQL}" >/tmp/sql-runner-source-guard.out 2>&1
SOURCE_GUARD_EXIT=$?
set -e
[[ "${SOURCE_GUARD_EXIT}" = "2" ]]
grep -q 'Refusing to run project SQL from the sql-runner source repository' /tmp/sql-runner-source-guard.out

set +e
SQL_RUNNER_CONFIG="${CONFIG_FILE}" \
  SQLCL_BIN="${FAKE_SQLCL}" \
  "${PROJECT_ROOT}/bin/run-sql.sh" --env dev --script examples/verify-connection.sql >/tmp/sql-runner-example-allowed.out 2>&1
EXAMPLE_ALLOWED_EXIT=$?
set -e
[[ "${EXAMPLE_ALLOWED_EXIT}" = "0" ]]
grep -q 'SQLCL_EXIT=0' /tmp/sql-runner-example-allowed.out

# The rest of the runner tests use a fixture project, so their logs stay out of this repository.
TREE_ROOT="${WORK_DIR}/tree-repo"
mkdir -p "${TREE_ROOT}/tree" "${TREE_ROOT}/config"
cp -R "${PROJECT_ROOT}/bin" "${TREE_ROOT}/bin"
printf 'dev = saved_dev\n' >"${TREE_ROOT}/config/connections.conf"
SESSION_COPY="${WORK_DIR}/session-copy.sql"
SQLCL_CALLED="${WORK_DIR}/sqlcl-called"
SQLCL_CWD="${WORK_DIR}/sqlcl-cwd"
SQLCL_STDIN="${WORK_DIR}/sqlcl-stdin"

# This fake SQLcl records the session file, its working directory and its stdin, then prints the
# file named by FAKE_LOG, or a "[RUN] END" line if FAKE_LOG is unset.
FAKE_SQLCL_SESSION="${WORK_DIR}/fake-sqlcl-session.sh"
cat >"${FAKE_SQLCL_SESSION}" <<SH
#!/usr/bin/env bash
touch "${SQLCL_CALLED}"
pwd >"${SQLCL_CWD}"
cat >"${SQLCL_STDIN}"
for ARG in "\$@"; do
  case "\${ARG}" in
    @*) cp "\${ARG#@}" "${SESSION_COPY}" ;;
  esac
done
if [[ -n "\${FAKE_LOG:-}" ]]; then
  cat "\${FAKE_LOG}"
else
  echo "[RUN] END 2026-01-01T00:00:00.000Z"
fi
exit 0
SH
chmod +x "${FAKE_SQLCL_SESSION}"

# run_tree <expected exit> <script> [runner args...]: runs the fixture's runner with the session fake.
RUN_OUT="${WORK_DIR}/run.out"
run_tree() {
  local expected="$1" script="$2" actual
  shift 2
  rm -f "${SQLCL_CALLED}" "${SESSION_COPY}"
  set +e
  SQL_RUNNER_CONFIG="${TREE_ROOT}/config/connections.conf" \
    DB_HISTORY_FILE="${WORK_DIR}/tree-history.sqlite" \
    SQLCL_BIN="${FAKE_SQLCL_SESSION}" \
    "${TREE_ROOT}/bin/run-sql.sh" --env dev --script "${script}" "$@" >"${RUN_OUT}" 2>&1
  actual=$?
  set -e
  if [[ "${actual}" != "${expected}" ]]; then
    echo "[FAIL] ${script}: expected exit ${expected}, got ${actual}" >&2
    cat "${RUN_OUT}" >&2
    exit 1
  fi
}

# expect_out <fixed text>: the last run's console output contains the text.
expect_out() {
  if ! grep -qF -- "$1" "${RUN_OUT}"; then
    echo "[FAIL] expected in output: $1" >&2
    cat "${RUN_OUT}" >&2
    exit 1
  fi
}

# expect_absent <pattern> <file>: the file has no line matching the pattern. A bare "! grep" would
# not stop the script under set -e.
expect_absent() {
  if grep -q -- "$1" "$2"; then
    echo "[FAIL] unexpected match for '$1' in $2" >&2
    exit 1
  fi
}

# expect_not_called: SQLcl was never started, so nothing reached a database.
expect_not_called() {
  if [[ -e "${SQLCL_CALLED}" ]]; then
    echo "[FAIL] SQLcl was started for a run that should stop before connecting" >&2
    exit 1
  fi
}

cat >"${TREE_ROOT}/tree/leaf.sql" <<'SQL'
select 1 from dual;
SQL

# The session is written to a file, run with @ from the project root, with nothing on stdin. It sets
# the substitution character and verify, never `set define off`, and disables parallel DML before
# the first step call, at both log levels.
for LOG_LEVEL_ARG in normal debug; do
  run_tree 0 tree/leaf.sql --log-level "${LOG_LEVEL_ARG}"
  [[ -f "${SESSION_COPY}" ]]
  [[ "$(cat "${SQLCL_CWD}")" = "$(cd "${TREE_ROOT}" && pwd -P)" || "$(cat "${SQLCL_CWD}")" = "${TREE_ROOT}" ]]
  [[ ! -s "${SQLCL_STDIN}" ]]
  grep -qx 'set define ¬' "${SESSION_COPY}"
  grep -qx 'set verify on' "${SESSION_COPY}"
  expect_absent 'set define off' "${SESSION_COPY}"
  grep -qx 'whenever sqlerror exit failure rollback' "${SESSION_COPY}"
  expect_absent 'sql.sqlcode' "${SESSION_COPY}"
  grep -qx '@¬step. tree/leaf.sql' "${SESSION_COPY}"
  grep -qx 'define step = bin/sql-runner/step.sql' "${SESSION_COPY}"
  PDML_LINE="$(grep -nx 'alter session disable parallel dml;' "${SESSION_COPY}" | head -n 1 | cut -d: -f1 || true)"
  STEP_LINE="$(grep -n '^@¬step\. ' "${SESSION_COPY}" | head -n 1 | cut -d: -f1 || true)"
  if [[ -z "${PDML_LINE}" || -z "${STEP_LINE}" || "${PDML_LINE}" -ge "${STEP_LINE}" ]]; then
    echo "[FAIL] --log-level ${LOG_LEVEL_ARG}: session must disable parallel DML before the first step call" >&2
    exit 1
  fi
  if [[ "${LOG_LEVEL_ARG}" = "debug" ]]; then
    grep -qx 'set echo on' "${SESSION_COPY}"
    grep -qx 'define _sr_echo = on' "${SESSION_COPY}"
  else
    grep -qx 'set echo off' "${SESSION_COPY}"
    grep -qx 'define _sr_echo = off' "${SESSION_COPY}"
  fi
done
expect_out 'RUN_MODE=leaf'
expect_out '[INFO] config/defines/dev.sql not found; no configuration defines loaded'
expect_absent '^@config/defines/' "${SESSION_COPY}"

# A configuration file, when present, runs before the step and defines its variables.
mkdir -p "${TREE_ROOT}/config/defines"
printf 'define app_schema = APP_OWNER\n' >"${TREE_ROOT}/config/defines/dev.sql"
cat >"${TREE_ROOT}/tree/uses-config.sql" <<'SQL'
select count(*) from ¬app_schema..items;
SQL
run_tree 0 tree/uses-config.sql
grep -qx '@config/defines/dev.sql' "${SESSION_COPY}"
DEFINES_LINE="$(grep -n '^@config/defines/dev.sql$' "${SESSION_COPY}" | cut -d: -f1)"
STEP_LINE="$(grep -n '^@¬step\. ' "${SESSION_COPY}" | cut -d: -f1)"
[[ "${DEFINES_LINE}" -lt "${STEP_LINE}" ]]
rm -rf "${TREE_ROOT}/config/defines"

# Tree reading: a full step path is followed and the run is a tree run.
cat >"${TREE_ROOT}/tree/00_root.sql" <<'SQL'
-- A root with two steps.
@¬step. tree/leaf.sql
@¬step. tree/10_phase.sql
SQL
cat >"${TREE_ROOT}/tree/10_phase.sql" <<'SQL'
@¬step. tree/leaf.sql
SQL
run_tree 0 tree/00_root.sql
expect_out 'RUN_MODE=tree'
expect_out 'TREE_SCRIPTS=3'
LATEST_LOG="$(ls -t "${TREE_ROOT}"/logs/dev/runs/*.log | head -n 1)"
grep -qx '\[INFO\] RUN_MODE=tree' "${LATEST_LOG}"
grep -qx '\[INFO\] TREE_SCRIPTS=3' "${LATEST_LOG}"

# A step path built from a substitution variable cannot be followed: exit 6, no connection.
cat >"${TREE_ROOT}/tree/variable-path.sql" <<'SQL'
define dir = tree
@¬step. ¬dir./leaf.sql
SQL
run_tree 6 tree/variable-path.sql
expect_out 'tree/variable-path.sql:2: step path is built from a substitution variable'
expect_not_called

# A child called with @@ is read, warned about, and runs untimed.
cat >"${TREE_ROOT}/tree/at-at.sql" <<'SQL'
@¬step. tree/leaf.sql
@@leaf.sql
SQL
run_tree 0 tree/at-at.sql
expect_out '[WARN] tree/at-at.sql:2: child called with @@'
expect_out 'runs untimed'
expect_out '[INFO] SUCCESS'
LATEST_LOG="$(ls -t "${TREE_ROOT}"/logs/dev/runs/*.log | head -n 1)"
grep -q '^\[WARN\] tree/at-at.sql:2: child called with @@' "${LATEST_LOG}"

# A script reached more than once is read once.
cat >"${TREE_ROOT}/tree/repeat.sql" <<'SQL'
@¬step. tree/leaf.sql
@¬step. tree/leaf.sql
@¬step. tree/10_phase.sql
SQL
run_tree 0 tree/repeat.sql
expect_out 'TREE_SCRIPTS=3'

# A loop of calls fails before connecting.
cat >"${TREE_ROOT}/tree/loop-a.sql" <<'SQL'
@¬step. tree/loop-b.sql
SQL
cat >"${TREE_ROOT}/tree/loop-b.sql" <<'SQL'
@¬step. tree/loop-a.sql
SQL
run_tree 6 tree/loop-a.sql
expect_out 'loop of script calls: tree/loop-a.sql -> tree/loop-b.sql -> tree/loop-a.sql'
expect_not_called

# A step script that does not exist fails before connecting.
cat >"${TREE_ROOT}/tree/missing-child.sql" <<'SQL'
@¬step. tree/leaf.sql
@¬step. tree/not-there.sql
SQL
run_tree 6 tree/missing-child.sql
expect_out 'tree/missing-child.sql:2: step script not found: tree/not-there.sql'
expect_not_called

# An undefined substitution variable anywhere in the tree fails before connecting. SQLcl would
# print "Substitution cancelled" and exit 0.
cat >"${TREE_ROOT}/tree/undefined-root.sql" <<'SQL'
@¬step. tree/undefined-leaf.sql
SQL
cat >"${TREE_ROOT}/tree/undefined-leaf.sql" <<'SQL'
-- A comment line is not substituted: ¬not_checked.
select '¬no_such_name.' from dual;
SQL
run_tree 6 tree/undefined-root.sql
expect_out '[ERROR] tree/undefined-leaf.sql:2: undefined substitution variable ¬no_such_name.'
expect_absent 'not_checked' "${RUN_OUT}"
expect_not_called

# Variables a script defines with define or column ... new_value count as defined.
cat >"${TREE_ROOT}/tree/defines-root.sql" <<'SQL'
define greeting = hello
column today new_value run_day
select to_char(sysdate, 'YYYYMMDD') today from dual;
@¬step. tree/defines-leaf.sql
SQL
cat >"${TREE_ROOT}/tree/defines-leaf.sql" <<'SQL'
select '¬greeting. ¬run_day.' from dual;
SQL
run_tree 0 tree/defines-root.sql

# A leaf in a tree run that changes the shared session gets a warning, not a failure.
cat >"${TREE_ROOT}/tree/state-root.sql" <<'SQL'
@¬step. tree/state-leaf.sql
SQL
cat >"${TREE_ROOT}/tree/state-leaf.sql" <<'SQL'
whenever sqlerror continue
select level from dual connect by level <= 2;
SQL
run_tree 0 tree/state-root.sql
expect_out "[WARN] tree/state-leaf.sql:1: leaf contains 'whenever'"
expect_absent "leaf contains 'connect'" "${RUN_OUT}"

# No "[RUN] END" line, as after "Substitution cancelled", is FAILURE with the four console lines.
CANNED_NO_END="${WORK_DIR}/canned-no-end.txt"
cat >"${CANNED_NO_END}" <<'TXT'
[STEP] BEGIN tree/00_root.sql 2026-01-01T00:00:00.100Z depth=1
[STEP] BEGIN tree/leaf.sql 2026-01-01T00:00:00.200Z depth=2
[STEP] END tree/leaf.sql 2026-01-01T00:00:00.300Z depth=2 elapsed=0.100s new_invalid=skipped
[STEP] BEGIN tree/10_phase.sql 2026-01-01T00:00:00.400Z depth=2
Substitution cancelled
TXT
FAKE_LOG="${CANNED_NO_END}" run_tree 1 tree/00_root.sql
expect_out '[ERROR] FAILURE'
expect_out '[ERROR] failed step: tree/10_phase.sql'
expect_out '[ERROR] first error: no [RUN] END line'
expect_out '[ERROR] log: logs/dev/runs/'
LATEST_LOG="$(ls -t "${TREE_ROOT}"/logs/dev/runs/*.log | head -n 1)"
grep -qx 'STATUS=FAILURE' "${LATEST_LOG}"

# The failed step is the latest BEGIN with no END, the same with echo off and with echo on. Echoed
# commands start with the command, so they are not read as [STEP] lines.
CANNED_ECHO_OFF="${WORK_DIR}/canned-echo-off.txt"
cat >"${CANNED_ECHO_OFF}" <<'TXT'
Session altered.
[STEP] BEGIN tree/00_root.sql 2026-01-01T00:00:00.100Z depth=1
[STEP] BEGIN tree/leaf.sql 2026-01-01T00:00:00.200Z depth=2
[STEP] END tree/leaf.sql 2026-01-01T00:00:00.300Z depth=2 elapsed=0.100s new_invalid=skipped
[STEP] BEGIN tree/10_phase.sql 2026-01-01T00:00:00.400Z depth=2
[STEP] BEGIN tree/leaf.sql 2026-01-01T00:00:00.500Z depth=3
[STEP] END tree/leaf.sql 2026-01-01T00:00:00.600Z depth=3 elapsed=0.100s new_invalid=skipped
ORA-00942: table or view does not exist
TXT
CANNED_ECHO_ON="${WORK_DIR}/canned-echo-on.txt"
cat >"${CANNED_ECHO_ON}" <<'TXT'
SQL> alter session disable parallel dml;
Session altered.
SQL> @¬step. tree/00_root.sql
[STEP] BEGIN tree/00_root.sql 2026-01-01T00:00:00.100Z depth=1
SQL> @¬step. tree/leaf.sql
[STEP] BEGIN tree/leaf.sql 2026-01-01T00:00:00.200Z depth=2
SQL> select 1 from dual;
SQL> prompt [STEP] END tree/fake.sql
[STEP] END tree/leaf.sql 2026-01-01T00:00:00.300Z depth=2 elapsed=0.100s new_invalid=skipped
SQL> @¬step. tree/10_phase.sql
[STEP] BEGIN tree/10_phase.sql 2026-01-01T00:00:00.400Z depth=2
SQL> @¬step. tree/leaf.sql
[STEP] BEGIN tree/leaf.sql 2026-01-01T00:00:00.500Z depth=3
SQL> select * from missing_table;
[STEP] END tree/leaf.sql 2026-01-01T00:00:00.600Z depth=3 elapsed=0.100s new_invalid=skipped
SQL> select * from missing_table_too;
ORA-00942: table or view does not exist
SQL> prompt [RUN] END fake
TXT
for CANNED in "${CANNED_ECHO_OFF}" "${CANNED_ECHO_ON}"; do
  FAKE_LOG="${CANNED}" run_tree 1 tree/00_root.sql
  expect_out '[ERROR] FAILURE'
  expect_out '[ERROR] failed step: tree/10_phase.sql'
  expect_out '[ERROR] first error: ORA-00942: table or view does not exist'
  expect_out '[ERROR] log: logs/dev/runs/'
done

# The runner indexes the steps of each run as it ends, and the failed steps have no END.
TREE_RUN_ID="$(sed -n 's|^\[ERROR\] log: logs/dev/runs/\(.*\)\.log$|\1|p' "${RUN_OUT}")"
[[ -n "${TREE_RUN_ID}" ]]
expect_eq 'runner-indexed steps' '1|failed 2|ok 3|failed 4|ok' \
  "$(sqlite3 "${WORK_DIR}/tree-history.sqlite" "select seq || '|' || status from steps where run_id = '${TREE_RUN_ID}' order by seq;" | tr '\n' ' ' | sed 's/ $//')"

# A leaf run names no failed step.
FAKE_LOG="${CANNED_NO_END}" run_tree 1 tree/leaf.sql
expect_out '[ERROR] FAILURE'
expect_absent 'failed step' "${RUN_OUT}"

# An error whose number is a multiple of 256 used to exit 0 and be logged as SUCCESS. Any ORA-, PLS-
# or SP2- line in the log must fail the run even when SQLcl exits 0.
for ERROR_LINE in \
  'ORA-01536: space quota exceeded for tablespace '"'"'DATA'"'"'' \
  'PLS-00201: identifier '"'"'X'"'"' must be declared' \
  'SP2-0310: unable to open file "missing.sql"'; do
  CANNED_ERROR="${WORK_DIR}/canned-error.txt"
  printf '%s\n[RUN] END 2026-01-01T00:00:00.000Z\n' "${ERROR_LINE}" >"${CANNED_ERROR}"
  FAKE_LOG="${CANNED_ERROR}" run_tree 1 tree/leaf.sql
  expect_out '[ERROR] FAILURE'
  expect_out "[ERROR] first error: ${ERROR_LINE}"
done

# A line that only mentions an error code mid-line does not fail the run.
CANNED_MENTION="${WORK_DIR}/canned-mention.txt"
printf 'Handled: no ORA-01536 here\n[RUN] END 2026-01-01T00:00:00.000Z\n' >"${CANNED_MENTION}"
FAKE_LOG="${CANNED_MENTION}" run_tree 0 tree/leaf.sql
expect_out 'SQLCL_EXIT=0'

# The installer copies the runner's SQL files and creates an empty config/defines/.
INSTALL_TARGET="${WORK_DIR}/install-target"
mkdir -p "${INSTALL_TARGET}"
"${PROJECT_ROOT}/skills/sql-runner/scripts/install-sql-runner.sh" --target "${INSTALL_TARGET}" --source local >/dev/null
for RUNNER_FILE in step.sql run_begin.sql run_end.sql read_tree.py; do
  [[ -f "${INSTALL_TARGET}/bin/sql-runner/${RUNNER_FILE}" ]]
done
[[ -d "${INSTALL_TARGET}/config/defines" ]]
[[ -z "$(ls -A "${INSTALL_TARGET}/config/defines")" ]]

echo "[INFO] Offline tests passed"
