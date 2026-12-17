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

# The runner starts "sql /nolog" in the project root and sends exactly the session of spec 3.2. The
# session must exit with failure on a SQL error, never with sql.sqlcode.
STDIN_COPY="${WORK_DIR}/sqlcl-stdin.txt"
FAKE_SQLCL_STDIN="${WORK_DIR}/fake-sqlcl-stdin.sh"
cat >"${FAKE_SQLCL_STDIN}" <<SH
#!/usr/bin/env bash
{ echo "args=\$*"; echo "cwd=\$(pwd)"; cat; } >"${STDIN_COPY}"
exit 0
SH
chmod +x "${FAKE_SQLCL_STDIN}"
SQL_RUNNER_CONFIG="${CONFIG_FILE}" \
  SQLCL_BIN="${FAKE_SQLCL_STDIN}" \
  "${PROJECT_ROOT}/bin/run-sql.sh" --env dev --script examples/verify-connection.sql >/dev/null 2>&1
printf '%s\n' "args=/nolog" "cwd=${PROJECT_ROOT}" '@bin/sql/session' '@bin/sql/connect saved_dev' \
  '@bin/sql/compile_schema' '@bin/sql/check_invalid WARN' "@${PROJECT_ROOT}/examples/verify-connection.sql" \
  '@bin/sql/compile_schema' '@bin/sql/check_invalid FAIL' \
  'exit success' | diff - "${STDIN_COPY}"
grep -qx 'whenever sqlerror exit failure rollback' "${PROJECT_ROOT}/bin/sql/session.sql"
! grep -q 'sql.sqlcode' "${PROJECT_ROOT}/bin/sql/session.sql"

# An error whose number is a multiple of 256 used to exit 0 and be logged as SUCCESS. Any ORA-, PLS-
# or SP2- line in the log must fail the run even when SQLcl exits 0.
ERROR_LINES=(
  'ORA-01536: space quota exceeded for tablespace '"'"'DATA'"'"''
  'PLS-00201: identifier '"'"'X'"'"' must be declared'
  'SP2-0310: unable to open file "missing.sql"'
  'SQL Error: ORA-00942: table or view does not exist'
  'SQL Error: PLS-00103: Encountered the symbol "END"'
  'SQL Error: SP2-0552: Bind variable "X" not declared.'
  'Unknown Command'
  'Unknown connection nosuch'
  '[ERROR] GUARD REFUSED nosuch: not in connections.conf'
  '[ERROR] CONNECT FAILED')
for ERROR_LINE in "${ERROR_LINES[@]}"; do
  FAKE_SQLCL_ERROR="${WORK_DIR}/fake-sqlcl-error.sh"
  printf '%s\n' "${ERROR_LINE}" >"${WORK_DIR}/error-line.txt"
  cat >"${FAKE_SQLCL_ERROR}" <<SH
#!/usr/bin/env bash
cat >/dev/null
cat "${WORK_DIR}/error-line.txt"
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
  grep -qxF "[ERROR] first error: ${ERROR_LINE}" "${WORK_DIR}/error-run.out"
  grep -Eqx '\[ERROR\] log: logs/dev/runs/[0-9_]+_verify_connection_[0-9]+\.log' "${WORK_DIR}/error-run.out"
  ! grep -q 'failed step' "${WORK_DIR}/error-run.out"
done

# The failed step is the name on the last BEGIN line that has no END line for that name.
FAKE_SQLCL_STEPS="${WORK_DIR}/fake-sqlcl-steps.sh"
cat >"${FAKE_SQLCL_STEPS}" <<'SH'
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n' '2026-12-15 10:00:00 BEGIN outer' '2026-12-15 10:00:01 BEGIN one' \
  '2026-12-15 10:00:02 END one' '2026-12-15 10:00:03 BEGIN two' 'ORA-00942: table or view does not exist'
exit 1
SH
chmod +x "${FAKE_SQLCL_STEPS}"
set +e
SQL_RUNNER_CONFIG="${CONFIG_FILE}" \
  SQLCL_BIN="${FAKE_SQLCL_STEPS}" \
  "${PROJECT_ROOT}/bin/run-sql.sh" --env dev --script examples/verify-connection.sql >"${WORK_DIR}/steps-run.out" 2>&1
set -e
grep -A3 -x '\[ERROR\] FAILURE' "${WORK_DIR}/steps-run.out" | sed 's/runs\/.*/runs/' | diff - <(printf '%s\n' \
  '[ERROR] FAILURE' '[ERROR] failed step: two' \
  '[ERROR] first error: ORA-00942: table or view does not exist' '[ERROR] log: logs/dev/runs')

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

# The connection guard (spec Section 3.6.1). It runs in the project root and writes tmp/guard_<run id>.sql.
GUARD_ROOT="${WORK_DIR}/guard-root"
mkdir -p "${GUARD_ROOT}"
printf '# map\ndev = saved_dev\nprod = saved_prod\nprod_admin = saved_admin\nexpect_db = ADBDEMO02\n' >"${GUARD_ROOT}/plain.conf"
printf 'dev = saved_dev\nprotected=yes\n' >"${GUARD_ROOT}/protected.conf"
# Run the guard for one connection and map, and print the file it wrote on one line.
guard() {
  (cd "${GUARD_ROOT}" && SQL_RUNNER_CONFIG="$2" SQL_RUNNER_RUN_ID=t1 ALLOW_PROD_SQL="${3:-}" \
    "${PROJECT_ROOT}/bin/sql/guard.sh" "$1" >"${WORK_DIR}/guard.out" && paste -sd'|' tmp/guard_t1.sql)
}
[[ "$(guard saved_dev plain.conf)" = 'prompt [INFO] GUARD OK saved_dev|define expect_db = "ADBDEMO02"' ]]
[[ ! -s "${WORK_DIR}/guard.out" ]]
[[ "$(guard nosuch plain.conf)" = 'prompt [ERROR] GUARD REFUSED nosuch: not in plain.conf|exit failure' ]]
[[ "$(guard ADBDEMO02 plain.conf)" = 'prompt [ERROR] GUARD REFUSED ADBDEMO02: not in plain.conf|exit failure' ]]
for CONN in saved_prod saved_admin; do
  [[ "$(guard "${CONN}" plain.conf)" = "prompt [ERROR] GUARD REFUSED ${CONN}: protected; set ALLOW_PROD_SQL=yes|exit failure" ]]
  [[ "$(guard "${CONN}" plain.conf yes)" = "prompt [INFO] GUARD OK ${CONN}|define expect_db = \"ADBDEMO02\"" ]]
done
[[ "$(guard saved_dev protected.conf)" = 'prompt [ERROR] GUARD REFUSED saved_dev: protected; set ALLOW_PROD_SQL=yes|exit failure' ]]
[[ "$(guard saved_dev protected.conf yes)" = 'prompt [INFO] GUARD OK saved_dev|define expect_db = ""' ]]
grep -qx '\[WARN\] no expect_db in protected.conf' "${WORK_DIR}/guard.out"
[[ "$(guard saved_dev missing.conf)" = 'prompt [ERROR] GUARD REFUSED saved_dev: connection map not found: missing.conf|exit failure' ]]
[[ "$(cd "${GUARD_ROOT}" && SQL_RUNNER_CONFIG=plain.conf "${PROJECT_ROOT}/bin/sql/guard.sh" saved_dev && cat tmp/guard_.sql)" = \
  "$(printf 'prompt [INFO] GUARD OK saved_dev\ndefine expect_db = "ADBDEMO02"')" ]]

# The runner's own --env check uses the same rule: prod, prod_*, or a map with protected=yes.
printf 'prod_tenancy = saved_tenancy\ndev = saved_dev\n' >"${WORK_DIR}/prod.conf"
printf 'dev = saved_dev\nprotected = yes\n' >"${WORK_DIR}/protected.conf"
for CASE in prod.conf:prod_tenancy protected.conf:dev; do
  set +e
  SQL_RUNNER_CONFIG="${WORK_DIR}/${CASE%%:*}" SQLCL_BIN="${FAKE_SQLCL}" \
    "${PROJECT_ROOT}/bin/run-sql.sh" --env "${CASE##*:}" --script examples/verify-connection.sql >"${WORK_DIR}/prod-run.out" 2>&1
  PROD_EXIT=$?
  set -e
  [[ "${PROD_EXIT}" = "2" ]]
  grep -q 'GUARD REFUSED saved_.*: protected; set ALLOW_PROD_SQL=yes' "${WORK_DIR}/prod-run.out"
done
# The runner's check is the guard's: a connection listed under any prod name is protected.
printf 'dev = saved_shared\nprod = saved_shared\n' >"${WORK_DIR}/shared.conf"
set +e
SQL_RUNNER_CONFIG="${WORK_DIR}/shared.conf" SQLCL_BIN="${FAKE_SQLCL}" \
  "${PROJECT_ROOT}/bin/run-sql.sh" --env dev --script examples/verify-connection.sql >"${WORK_DIR}/prod-run.out" 2>&1
PROD_EXIT=$?
set -e
[[ "${PROD_EXIT}" = "2" ]]
grep -qx '\[ERROR\] GUARD REFUSED saved_shared: protected; set ALLOW_PROD_SQL=yes' "${WORK_DIR}/prod-run.out"
[[ -z "$(find "${PROJECT_ROOT}/tmp" -name 'guard_*_verify_connection_*.sql')" ]]
SQL_RUNNER_CONFIG="${WORK_DIR}/prod.conf" ALLOW_PROD_SQL=yes SQLCL_BIN="${FAKE_SQLCL}" \
  "${PROJECT_ROOT}/bin/run-sql.sh" --env prod_tenancy --script examples/verify-connection.sql >"${WORK_DIR}/prod-run.out" 2>&1
grep -q 'SQLCL_EXIT=0' "${WORK_DIR}/prod-run.out"

# Query mode (spec Section 3.7), with a stub SQLcl that prints the text of each prompt line and a
# CONNECTED line for the connect. STUB_EXIT sets its exit code.
QUERY_STUB="${WORK_DIR}/fake-sqlcl-query.sh"
cat >"${QUERY_STUB}" <<'SH'
#!/usr/bin/env bash
while IFS= read -r line; do
  case "${line}" in
    @bin/sql/connect\ *) echo "[INFO] CONNECTED STUB@DB" ;;
    prompt\ *) echo "${line#prompt }" ;;
  esac
done
exit "${STUB_EXIT:-0}"
SH
chmod +x "${QUERY_STUB}"
printf 'dev = saved_dev\nprod = saved_prod\nexpect_db = STUBDB\n' >"${WORK_DIR}/query.conf"
# Run query mode with SQL on standard input. Keep standard output and standard error apart.
query() {
  QUERY_EXIT=0
  SQL_RUNNER_CONFIG="${WORK_DIR}/query.conf" SQLCL_BIN="${SQLCL_BIN_QUERY:-${QUERY_STUB}}" \
    "${PROJECT_ROOT}/bin/run-sql.sh" --query "$@" >"${WORK_DIR}/q.out" 2>"${WORK_DIR}/q.err" || QUERY_EXIT=$?
}

# Started directly, query.sh is refused.
set +e
"${PROJECT_ROOT}/bin/sql/query.sh" --env dev </dev/null >"${WORK_DIR}/q.out" 2>&1
DIRECT_EXIT=$?
set -e
[[ "${DIRECT_EXIT}" = "2" ]]
grep -qx '\[ERROR\] use bin/run-sql.sh --query' "${WORK_DIR}/q.out"

# A connection not in the map, and a protected one without ALLOW_PROD_SQL=yes, are refused before SQLcl starts.
STARTED_STUB="${WORK_DIR}/fake-sqlcl-started.sh"
printf '#!/usr/bin/env bash\ntouch "%s/started"\n' "${WORK_DIR}" >"${STARTED_STUB}"
chmod +x "${STARTED_STUB}"
SQLCL_BIN_QUERY="${STARTED_STUB}" query --connection nosuch </dev/null
[[ "${QUERY_EXIT}" = "2" ]]
grep -qx "\[ERROR\] GUARD REFUSED nosuch: not in ${WORK_DIR}/query.conf" "${WORK_DIR}/q.err"
SQLCL_BIN_QUERY="${STARTED_STUB}" query --env prod </dev/null
[[ "${QUERY_EXIT}" = "2" ]]
grep -qx '\[ERROR\] GUARD REFUSED saved_prod: protected; set ALLOW_PROD_SQL=yes' "${WORK_DIR}/q.err"
SQLCL_BIN_QUERY="${STARTED_STUB}" query --env nosuch </dev/null
[[ "${QUERY_EXIT}" = "2" ]]
[[ ! -e "${WORK_DIR}/started" ]]

# The session text: settings, the guarded connect, &1 for SQL on standard input, the marker, the SQL, exit.
INPUT_STUB="${WORK_DIR}/fake-sqlcl-input.sh"
printf '#!/usr/bin/env bash\n{ echo "args=$*"; echo "cwd=$(pwd)"; cat; } >"%s/input.txt"\n' "${WORK_DIR}" >"${INPUT_STUB}"
chmod +x "${INPUT_STUB}"
printf 'select 1 from dual;\n' | SQLCL_BIN_QUERY="${INPUT_STUB}" query --env dev -- 'a b' two
printf '%s\n' 'args=-S /nolog' "cwd=${PROJECT_ROOT}" 'whenever oserror exit failure' \
  'whenever sqlerror exit failure rollback' '@bin/sql/connect saved_dev' 'set define on verify off timing off' \
  'define 1 = "a b"' 'define 2 = "two"' 'prompt [SQL_RUNNER_QUERY_OUTPUT]' 'select 1 from dual;' '' 'exit' |
  diff - "${WORK_DIR}/input.txt"
SQLCL_BIN_QUERY="${INPUT_STUB}" query --env dev --script examples/verify-connection.sql -- x </dev/null
grep -qxF "@\"${PROJECT_ROOT}/examples/verify-connection.sql\" \"x\"" "${WORK_DIR}/input.txt"
# With --allow-errors the caller's SQL carries on after an error; the connect before it does not.
SQLCL_BIN_QUERY="${INPUT_STUB}" query --env dev --allow-errors </dev/null
sed -n '5,7p' "${WORK_DIR}/input.txt" | diff - <(printf '%s\n' '@bin/sql/connect saved_dev' \
  'set define on verify off timing off' 'whenever sqlerror continue none')
query --env dev -- 'say "hi"' </dev/null
[[ "${QUERY_EXIT}" = "2" ]]

# Output after the marker reaches standard output unchanged; lines before it go to standard error.
printf 'prompt   two  spaces\nprompt second\n' | query --env dev
[[ "${QUERY_EXIT}" = "0" ]]
printf '%s\n' '  two  spaces' 'second' | diff - "${WORK_DIR}/q.out"
grep -qx '\[INFO\] CONNECTED STUB@DB' "${WORK_DIR}/q.err"
[[ "$(printf 'prompt value\n' | SQL_RUNNER_CONFIG="${WORK_DIR}/query.conf" SQLCL_BIN="${QUERY_STUB}" \
  "${PROJECT_ROOT}/bin/run-sql.sh" --query --env dev 2>/dev/null)" = "value" ]]

# Each failure line of Section 3.3 gives exit code 1 and the first error; --allow-errors gives 0.
for ERROR_LINE in "${ERROR_LINES[@]}"; do
  printf 'prompt ok\nprompt %s\nprompt ORA-99999: later\n' "${ERROR_LINE}" | query --env dev
  [[ "${QUERY_EXIT}" = "1" ]]
  grep -qxF "[ERROR] first error: ${ERROR_LINE}" "${WORK_DIR}/q.err"
done
printf 'prompt ORA-01536: data\n' | query --env dev --allow-errors
[[ "${QUERY_EXIT}" = "0" ]]
grep -qx 'ORA-01536: data' "${WORK_DIR}/q.out"
[[ -z "$(grep '^\[ERROR\]' "${WORK_DIR}/q.err")" ]]
# SQLcl exiting non-zero fails the command, with or without --allow-errors.
printf 'prompt fine\n' | STUB_EXIT=3 query --env dev --allow-errors
[[ "${QUERY_EXIT}" = "3" ]]
# If the marker never appears, the connect failed and the command fails.
NO_MARKER_STUB="${WORK_DIR}/fake-sqlcl-no-marker.sh"
printf '#!/usr/bin/env bash\ncat >/dev/null\necho "[INFO] GUARD OK saved_dev"\n' >"${NO_MARKER_STUB}"
chmod +x "${NO_MARKER_STUB}"
SQLCL_BIN_QUERY="${NO_MARKER_STUB}" query --env dev --allow-errors </dev/null
[[ "${QUERY_EXIT}" = "1" ]]
grep -qx '\[ERROR\] first error: the session ended before the query ran' "${WORK_DIR}/q.err"

# After a run whose SQL holds a secret, no file in the project, its tmp/ and logs/, or the test's own
# folder holds it. The secret is made here so that this file does not hold it, and the output is
# kept in a variable, not a file.
SECRET="query_secret_$$_${RANDOM}${RANDOM}"
SECRET_OUT="$(printf 'prompt %s\n' "${SECRET}" | SQL_RUNNER_CONFIG="${WORK_DIR}/query.conf" \
  SQLCL_BIN="${QUERY_STUB}" "${PROJECT_ROOT}/bin/run-sql.sh" --query --env dev 2>/dev/null)"
[[ "${SECRET_OUT}" = "${SECRET}" ]]
[[ -z "$(grep -rlsF "${SECRET}" "${PROJECT_ROOT}" "${WORK_DIR}")" ]]
[[ -z "$(find "${PROJECT_ROOT}/tmp" -name 'guard_query_*')" ]]

# A script name with a space or other characters gives a run id of letters, digits and _ only.
SPACED_SQL="${WORK_DIR}/my script-v2.sql"
printf 'select 1 from dual;\n' >"${SPACED_SQL}"
SQL_RUNNER_CONFIG="${CONFIG_FILE}" SQL_RUNNER_ALLOW_SOURCE_REPO_RUN=yes SQLCL_BIN="${FAKE_SQLCL}" \
  "${PROJECT_ROOT}/bin/run-sql.sh" --env dev --script "${SPACED_SQL}" >"${WORK_DIR}/spaced-run.out" 2>&1
grep -Eqx '\[INFO\] RUN_ID=[0-9]{8}_[0-9]{6}_my_script_v2_[0-9]+' "${WORK_DIR}/spaced-run.out"
grep -q 'SQLCL_EXIT=0' "${WORK_DIR}/spaced-run.out"

# The installer copies only the runner's scripts into a project, never bin/install-road-secrets.sh.
# It leaves the modes of a project's own scripts in bin/ alone and keeps its own connections.conf.example.
INSTALL_TARGET="${WORK_DIR}/install-target"
mkdir -p "${INSTALL_TARGET}/bin" "${INSTALL_TARGET}/config"
printf 'dev = project_own\n' >"${INSTALL_TARGET}/config/connections.conf.example"
printf '#!/usr/bin/env bash\n' >"${INSTALL_TARGET}/bin/project-own.sh"
chmod 644 "${INSTALL_TARGET}/bin/project-own.sh"
"${PROJECT_ROOT}/skills/sql-runner/scripts/install-sql-runner.sh" --target "${INSTALL_TARGET}" --source local >/dev/null
[[ -x "${INSTALL_TARGET}/bin/run-sql.sh" ]]
[[ -x "${INSTALL_TARGET}/bin/db-history-init.sh" ]]
for SQL_FILE in "${PROJECT_ROOT}/bin/sql/"*.sql; do
  [[ -f "${INSTALL_TARGET}/bin/sql/$(basename "${SQL_FILE}")" ]]
done
[[ -x "${INSTALL_TARGET}/bin/sql/guard.sh" && -x "${INSTALL_TARGET}/bin/sql/query.sh" ]]
[[ -f "${INSTALL_TARGET}/bin/sql/abort.sql" && -f "${INSTALL_TARGET}/bin/sql/connected.sql" ]]
[[ ! -e "${INSTALL_TARGET}/bin/install-road-secrets.sh" ]]
[[ ! -x "${INSTALL_TARGET}/bin/project-own.sh" ]]
printf 'dev = project_own\n' | cmp -s - "${INSTALL_TARGET}/config/connections.conf.example"

echo "[INFO] Offline tests passed"
