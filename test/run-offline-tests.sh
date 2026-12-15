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
FAKE_SQLCL="${WORK_DIR}/fake-sqlcl.sh"
cat >"${FAKE_SQLCL}" <<'SH'
#!/usr/bin/env bash
cat >/dev/null
echo "SQLcl fake"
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

# The session must exit with failure on a SQL error, never with sql.sqlcode.
STDIN_COPY="${WORK_DIR}/sqlcl-stdin.txt"
FAKE_SQLCL_STDIN="${WORK_DIR}/fake-sqlcl-stdin.sh"
cat >"${FAKE_SQLCL_STDIN}" <<SH
#!/usr/bin/env bash
cat >"${STDIN_COPY}"
exit 0
SH
chmod +x "${FAKE_SQLCL_STDIN}"
SQL_RUNNER_CONFIG="${CONFIG_FILE}" \
  SQLCL_BIN="${FAKE_SQLCL_STDIN}" \
  "${PROJECT_ROOT}/bin/run-sql.sh" --env dev --script examples/verify-connection.sql >/dev/null 2>&1
grep -qx 'whenever sqlerror exit failure rollback' "${STDIN_COPY}"
! grep -q 'sql.sqlcode' "${STDIN_COPY}"

# Every session disables parallel DML before the script runs, at both log levels.
for LOG_LEVEL_ARG in normal debug; do
  rm -f "${STDIN_COPY}"
  SQL_RUNNER_CONFIG="${CONFIG_FILE}" \
    SQLCL_BIN="${FAKE_SQLCL_STDIN}" \
    "${PROJECT_ROOT}/bin/run-sql.sh" --env dev --script examples/verify-connection.sql \
    --log-level "${LOG_LEVEL_ARG}" >/dev/null 2>&1
  PDML_LINE="$(grep -nx 'alter session disable parallel dml;' "${STDIN_COPY}" | head -n 1 | cut -d: -f1 || true)"
  SCRIPT_LINE="$(grep -n '^@' "${STDIN_COPY}" | head -n 1 | cut -d: -f1 || true)"
  if [[ -z "${PDML_LINE}" || -z "${SCRIPT_LINE}" || "${PDML_LINE}" -ge "${SCRIPT_LINE}" ]]; then
    echo "[FAIL] --log-level ${LOG_LEVEL_ARG}: session must disable parallel DML before @script" >&2
    exit 1
  fi
done

# An error whose number is a multiple of 256 used to exit 0 and be logged as SUCCESS. Any ORA-, PLS-
# or SP2- line in the log must fail the run even when SQLcl exits 0.
for ERROR_LINE in \
  'ORA-01536: space quota exceeded for tablespace '"'"'DATA'"'"'' \
  'PLS-00201: identifier '"'"'X'"'"' must be declared' \
  'SP2-0310: unable to open file "missing.sql"'; do
  FAKE_SQLCL_ERROR="${WORK_DIR}/fake-sqlcl-error.sh"
  cat >"${FAKE_SQLCL_ERROR}" <<SH
#!/usr/bin/env bash
cat >/dev/null
echo "${ERROR_LINE}"
exit 0
SH
  chmod +x "${FAKE_SQLCL_ERROR}"
  set +e
  SQL_RUNNER_CONFIG="${CONFIG_FILE}" \
    SQLCL_BIN="${FAKE_SQLCL_ERROR}" \
    "${PROJECT_ROOT}/bin/run-sql.sh" --env dev --script examples/verify-connection.sql >"${WORK_DIR}/error-run.out" 2>&1
  ERROR_RUN_EXIT=$?
  set -e
  [[ "${ERROR_RUN_EXIT}" = "1" ]]
  grep -q '\[ERROR\] FAILURE' "${WORK_DIR}/error-run.out"
done

# A line that only mentions an error code mid-line does not fail the run.
FAKE_SQLCL_MENTION="${WORK_DIR}/fake-sqlcl-mention.sh"
cat >"${FAKE_SQLCL_MENTION}" <<'SH'
#!/usr/bin/env bash
cat >/dev/null
echo "Handled: no ORA-01536 here"
exit 0
SH
chmod +x "${FAKE_SQLCL_MENTION}"
SQL_RUNNER_CONFIG="${CONFIG_FILE}" \
  SQLCL_BIN="${FAKE_SQLCL_MENTION}" \
  "${PROJECT_ROOT}/bin/run-sql.sh" --env dev --script examples/verify-connection.sql >"${WORK_DIR}/mention-run.out" 2>&1
grep -q 'SQLCL_EXIT=0' "${WORK_DIR}/mention-run.out"

echo "[INFO] Offline tests passed"
