#!/usr/bin/env bash
set -euo pipefail

# Configure tool locations relative to the project root.
SQLCL_BIN="${SQLCL_BIN:-sql}"
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DB_HISTORY_COMMON="${PROJECT_ROOT}/bin/db-history-common.sh"
SQL_RUNNER_CONFIG="${SQL_RUNNER_CONFIG:-${PROJECT_ROOT}/config/connections.conf}"

if [[ -f "${DB_HISTORY_COMMON}" ]]; then
  # shellcheck source=bin/db-history-common.sh
  source "${DB_HISTORY_COMMON}"
fi

# Print the accepted command-line contract.
usage() {
  cat >&2 <<'EOF'
Usage: bin/run-sql.sh --env <name> --script <file.sql> [--log-level normal|debug]

The script and every script it calls with @¬step. <path> run in one SQLcl session.
Exit codes: 0 success, 1 failure during the run, 2 bad arguments or configuration,
6 a script tree that cannot be run (nothing is sent to the database).

Connection names are loaded from config/connections.conf by default.
Override with SQL_RUNNER_CONFIG=/path/to/connections.conf.
EOF
}

ENV_NAME=""
SCRIPT_ARG=""
LOG_LEVEL="normal"

# Parse required environment and script arguments.
while [[ $# -gt 0 ]]; do
  case "$1" in
    --env)
      [[ $# -ge 2 ]] || { usage; exit 2; }
      ENV_NAME="$2"
      shift 2
      ;;
    --script)
      [[ $# -ge 2 ]] || { usage; exit 2; }
      SCRIPT_ARG="$2"
      shift 2
      ;;
    --log-level)
      [[ $# -ge 2 ]] || { usage; exit 2; }
      LOG_LEVEL="$2"
      shift 2
      ;;
    *)
      usage
      exit 2
      ;;
  esac
done

# Reject incomplete or invalid invocation parameters early.
if [[ -z "${ENV_NAME}" || -z "${SCRIPT_ARG}" ]]; then
  usage
  exit 2
fi

if [[ "${LOG_LEVEL}" != "normal" && "${LOG_LEVEL}" != "debug" ]]; then
  echo "[ERROR] Invalid log level: ${LOG_LEVEL}" >&2
  usage
  exit 2
fi

load_connection() {
  local env_name="$1"
  local config_file="$2"

  if [[ ! -f "${config_file}" ]]; then
    return 3
  fi

  awk -F= -v env_name="${env_name}" '
    /^[[:space:]]*($|#)/ {
      next
    }
    {
      key = $1
      value = substr($0, index($0, "=") + 1)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", value)
      if (key == env_name) {
        print value
        found = 1
        exit
      }
    }
    END {
      if (!found) {
        exit 1
      }
    }
  ' "${config_file}"
}

set +e
CONNECTION="$(load_connection "${ENV_NAME}" "${SQL_RUNNER_CONFIG}")"
LOAD_CONNECTION_EXIT=$?
set -e

if [[ "${LOAD_CONNECTION_EXIT}" -ne 0 ]]; then
  if [[ "${LOAD_CONNECTION_EXIT}" -eq 3 ]]; then
    echo "[ERROR] SQL runner config not found: ${SQL_RUNNER_CONFIG}" >&2
    echo "[ERROR] Copy config/connections.conf.example to config/connections.conf and edit it" >&2
  else
    echo "[ERROR] Unknown environment: ${ENV_NAME}" >&2
    echo "[ERROR] Add '${ENV_NAME}=<sqlcl-saved-connection>' to ${SQL_RUNNER_CONFIG}" >&2
  fi
  usage
  exit 2
fi

if [[ -z "${CONNECTION}" ]]; then
  echo "[ERROR] Empty SQLcl connection for environment: ${ENV_NAME}" >&2
  exit 2
fi

if [[ "${ENV_NAME}" = "prod" && "${ALLOW_PROD_SQL:-}" != "yes" ]]; then
  echo "[ERROR] Production SQL execution requires ALLOW_PROD_SQL=yes" >&2
  exit 2
fi

# Resolve the script path so callers can use absolute or project-relative paths.
if [[ "${SCRIPT_ARG}" = /* ]]; then
  SCRIPT_PATH="${SCRIPT_ARG}"
else
  SCRIPT_PATH="${PROJECT_ROOT}/${SCRIPT_ARG}"
fi

is_sql_runner_source_repo() {
  [[ -f "${PROJECT_ROOT}/skills/sql-runner/SKILL.md" ]] || return 1
  git -C "${PROJECT_ROOT}" remote get-url origin 2>/dev/null |
    grep -Eq '(^|[:/])simongriffiths/sql-runner(\.git)?$'
}

is_source_repo_example_script() {
  case "${SCRIPT_PATH}" in
    "${PROJECT_ROOT}/examples/"*)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

if is_sql_runner_source_repo && ! is_source_repo_example_script && [[ "${SQL_RUNNER_ALLOW_SOURCE_REPO_RUN:-}" != "yes" ]]; then
  echo "[ERROR] Refusing to run project SQL from the sql-runner source repository" >&2
  echo "[ERROR] Install sql-runner into the target project and run that project's bin/run-sql.sh" >&2
  echo "[ERROR] Override only for intentional source-repo maintenance with SQL_RUNNER_ALLOW_SOURCE_REPO_RUN=yes" >&2
  exit 2
fi

# Fail before execution if the target script or SQLcl binary is missing.
if [[ ! -f "${SCRIPT_PATH}" ]]; then
  echo "[ERROR] SQL script not found: ${SCRIPT_ARG}" >&2
  exit 2
fi

if ! SQLCL_CMD="$(command -v "${SQLCL_BIN}" 2>/dev/null)"; then
  echo "[ERROR] SQLcl binary not found on PATH: ${SQLCL_BIN}" >&2
  exit 2
fi

RUNNER_SQL_DIR="${PROJECT_ROOT}/bin/sql-runner"
for RUNNER_FILE in step.sql run_begin.sql run_end.sql read_tree.py; do
  if [[ ! -f "${RUNNER_SQL_DIR}/${RUNNER_FILE}" ]]; then
    echo "[ERROR] Runner file missing: bin/sql-runner/${RUNNER_FILE}. Reinstall sql-runner." >&2
    exit 2
  fi
done

if ! command -v python3 >/dev/null 2>&1; then
  echo "[ERROR] python3 not found on PATH; the runner needs it to read the script tree" >&2
  exit 2
fi

# Paths in the session and in step calls are relative to the project root, which is SQLcl's working
# directory. A script outside the project keeps its absolute path.
project_relative() {
  case "$1" in
    "${PROJECT_ROOT}/"*) printf '%s\n' "${1#"${PROJECT_ROOT}/"}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

SCRIPT_REL="$(project_relative "${SCRIPT_PATH}")"
DEFINES_REL="config/defines/${ENV_NAME}.sql"
DEFINES_FILE="${PROJECT_ROOT}/${DEFINES_REL}"
if [[ -f "${DEFINES_FILE}" ]]; then
  DEFINES_NOTE=""
else
  DEFINES_NOTE="[INFO] ${DEFINES_REL} not found; no configuration defines loaded"
fi

# Read the script tree before connecting (spec Sections 6.5 and 9.1). Exit 6 if it cannot be run.
set +e
TREE_OUTPUT="$(
  python3 -I "${RUNNER_SQL_DIR}/read_tree.py" \
    --root "${PROJECT_ROOT}" \
    --script "${SCRIPT_PATH}" \
    --defines "${DEFINES_FILE}" \
    --defined "step,run_mode,_sr_echo,_sr_run"
)"
TREE_EXIT=$?
set -e

RUN_MODE="$(printf '%s\n' "${TREE_OUTPUT}" | sed -n 's/^RUN_MODE=//p')"
TREE_SCRIPTS="$(printf '%s\n' "${TREE_OUTPUT}" | sed -n 's/^TREE_SCRIPTS=//p')"
TREE_MESSAGES="$(printf '%s\n' "${TREE_OUTPUT}" | grep -E '^\[(WARN|ERROR)\] ' || true)"

if [[ -n "${TREE_MESSAGES}" ]]; then
  printf '%s\n' "${TREE_MESSAGES}" >&2
fi

if [[ "${TREE_EXIT}" -ne 0 ]]; then
  if [[ "${TREE_EXIT}" -eq 6 ]]; then
    echo "[ERROR] The script tree cannot be run; nothing was sent to the database" >&2
    exit 6
  fi
  echo "[ERROR] Could not read the script tree (read_tree.py exit ${TREE_EXIT})" >&2
  exit 2
fi
script_sha256() {
  if [[ -n "${SCRIPT_SHA256:-}" ]]; then
    printf '%s\n' "${SCRIPT_SHA256}"
  elif declare -F db_history_hash_file >/dev/null 2>&1; then
    db_history_hash_file "${SCRIPT_PATH}"
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "${SCRIPT_PATH}" | awk '{print $1}'
  elif command -v sha256sum >/dev/null 2>&1; then
    sha256sum "${SCRIPT_PATH}" | awk '{print $1}'
  else
    printf 'unavailable\n'
  fi
}

extract_intent() {
  awk '
    /^[[:space:]]*--[[:space:]]*INTENT:[[:space:]]*$/ {
      inside = 1
      next
    }
    /^[[:space:]]*--[[:space:]]*END[[:space:]]+INTENT[[:space:]]*$/ {
      exit
    }
    inside {
      line = $0
      sub(/^[[:space:]]*--[[:space:]]?/, "", line)
      print line
    }
  ' "${SCRIPT_PATH}"
}

git_commit() {
  if git -C "${PROJECT_ROOT}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git -C "${PROJECT_ROOT}" rev-parse --short HEAD 2>/dev/null || printf 'unknown\n'
  else
    printf 'unknown\n'
  fi
}

git_dirty() {
  if git -C "${PROJECT_ROOT}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    if [[ -n "$(git -C "${PROJECT_ROOT}" status --porcelain 2>/dev/null)" ]]; then
      printf 'true\n'
    else
      printf 'false\n'
    fi
  else
    printf 'unknown\n'
  fi
}

# Build a collision-free log file name using the resolved script name.
TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
SCRIPT_NAME="$(basename "${SCRIPT_PATH}")"
SCRIPT_STEM="${SCRIPT_NAME%.sql}"
RUN_ID="${TIMESTAMP}_${SCRIPT_STEM}_$$"
# step.sql and run_end.sql end their lines with run=<RUN_TOKEN>, and only such lines are read, so a
# line a script prints cannot pass for one. The token is the run id with anything but letters,
# digits, "_", "." and "-" made "_", as bin/db-history-common.sh does.
RUN_TOKEN="${RUN_ID//[^A-Za-z0-9_.-]/_}"
LOG_DIR="${PROJECT_ROOT}/logs/${ENV_NAME}/runs"
LOG_FILE="${LOG_DIR}/${RUN_ID}.log"
LOG_REL="$(project_relative "${LOG_FILE}")"
SCRIPT_SHA256="$(script_sha256)"
GIT_COMMIT="$(git_commit)"
GIT_DIRTY="$(git_dirty)"
INTENT_TEXT="$(extract_intent)"

if ! mkdir -p "${LOG_DIR}"; then
  echo "[ERROR] Failed to create log directory: ${LOG_DIR}" >&2
  exit 2
fi

if [[ "${LOG_LEVEL}" = "debug" ]]; then
  ECHO_VALUE="on"
else
  ECHO_VALUE="off"
fi

# Write a stable log header before invoking SQLcl.
cat >"${LOG_FILE}" <<EOF2
[INFO] START

[INFO] RUN_ID=${RUN_ID}
[INFO] ENV=${ENV_NAME}
[INFO] CONNECTION=${CONNECTION}
[INFO] SCRIPT=${SCRIPT_ARG}
[INFO] SCRIPT_PATH=${SCRIPT_PATH}
[INFO] SCRIPT_SHA256=${SCRIPT_SHA256}
[INFO] RUN_MODE=${RUN_MODE}
[INFO] TREE_SCRIPTS=${TREE_SCRIPTS}
[INFO] GIT_COMMIT=${GIT_COMMIT}
[INFO] GIT_DIRTY=${GIT_DIRTY}
[INFO] LOG_LEVEL=${LOG_LEVEL}
[INFO] TIMESTAMP=${TIMESTAMP}
[INFO] LOG_FILE=${LOG_FILE}
EOF2
if [[ -n "${DEFINES_NOTE}" ]]; then
  echo "${DEFINES_NOTE}" >>"${LOG_FILE}"
fi
if [[ -n "${TREE_MESSAGES}" ]]; then
  printf '%s\n' "${TREE_MESSAGES}" >>"${LOG_FILE}"
fi
cat >>"${LOG_FILE}" <<EOF2

[INTENT]
${INTENT_TEXT}
[END INTENT]

[ACTION]
EOF2

echo "[INFO] START"
echo "[INFO] RUN_ID=${RUN_ID}"
echo "[INFO] ENV=${ENV_NAME}"
echo "[INFO] CONNECTION=${CONNECTION}"
echo "[INFO] SCRIPT=${SCRIPT_ARG}"
echo "[INFO] RUN_MODE=${RUN_MODE}"
echo "[INFO] TREE_SCRIPTS=${TREE_SCRIPTS}"
echo "[INFO] LOG_FILE=${LOG_FILE}"
echo "[INFO] LOG_LEVEL=${LOG_LEVEL}"
if [[ -n "${DEFINES_NOTE}" ]]; then
  echo "${DEFINES_NOTE}"
fi

# The session goes to SQLcl as a UTF-8 file run with @, never on stdin: SQLcl 26.3 decodes stdin as
# Latin-1, so `set define ¬` would fail (spec Section 8).
RUN_TMP="$(mktemp -d "${TMPDIR:-/tmp}/sql-runner-run.XXXXXX")"
trap 'rm -rf "${RUN_TMP}"' EXIT
SESSION_FILE="${RUN_TMP}/session.sql"

{
  cat <<'EOF2'
whenever oserror exit failure rollback
whenever sqlerror exit failure rollback
set feedback on
set timing on
set serveroutput on size unlimited
set define ¬
set verify on
set sqlblanklines on
EOF2
  echo "set echo ${ECHO_VALUE}"
  echo "alter session disable parallel dml;"
  if [[ -z "${DEFINES_NOTE}" ]]; then
    echo "@${DEFINES_REL}"
  fi
  echo "define _sr_echo = ${ECHO_VALUE}"
  echo "define _sr_run = ${RUN_TOKEN}"
  echo "define step = bin/sql-runner/step.sql"
  echo "define run_mode = ${RUN_MODE}"
  echo "@bin/sql-runner/run_begin.sql"
  echo "@¬step. ${SCRIPT_REL}"
  cat <<'EOF2'
prompt [INFO] USER_ERRORS_CHECK
select
    name,
    type,
    line,
    position,
    text
from user_errors
order by
    name,
    type,
    sequence;
@bin/sql-runner/run_end.sql
exit success
EOF2
} >"${SESSION_FILE}"

# Run the session from the project root and capture all output. In debug mode mirror it to the console.
# SQLcl runs without -S, as in v1: under -S, SQLcl 26.3.2 prints nothing for `set echo on`, so a debug
# log would not show the statements. The banner and the "SQL>" prompts this adds never start with
# an error code, "[STEP] " or "[RUN] ".
set +e
if [[ "${LOG_LEVEL}" = "debug" ]]; then
  (cd "${PROJECT_ROOT}" && "${SQLCL_CMD}" -name "${CONNECTION}" "@${SESSION_FILE}" </dev/null 2>&1) |
    tee -a "${LOG_FILE}"
else
  (cd "${PROJECT_ROOT}" && "${SQLCL_CMD}" -name "${CONNECTION}" "@${SESSION_FILE}" </dev/null 2>&1) |
    tee -a "${LOG_FILE}" >/dev/null
fi
SQLCL_EXIT=${PIPESTATUS[0]}
set -e

# Any error line fails the run even if SQLcl exited 0. The exit code is "failure", never sql.sqlcode:
# an exit code keeps only the low 8 bits, so an error whose number is a multiple of 256 (ORA-01536,
# quota exceeded) used to exit 0 and be logged as SUCCESS. An error line is one that starts with
# ORA-, PLS- or SP2-, or with SQLcl's "SQL Error: " before one of those, or "Unknown Command", or
# "Unknown connection". SQLcl reports a line it cannot parse, such as a stray PL/SQL declaration,
# with "Unknown Command" and does not trigger whenever sqlerror. The first error shows the ORA- text
# without "SQL Error: ", and for "Unknown Command" the command from SQLcl's "In command -" line.
first_error() {
  awk '
    { line = $0; sub(/[ \t\r]+$/, "", line) }
    line ~ /^(ORA|PLS|SP2)-[0-9]/ || line ~ /^Unknown connection([^A-Za-z0-9_]|$)/ { print line; exit }
    line ~ /^SQL Error: (ORA|PLS|SP2)-[0-9]/ { sub(/^SQL Error: /, "", line); print line; exit }
    line ~ /^Unknown Command([: ]|$)/ {
      if (line == "Unknown Command" && command != "") {
        line = line ": " command
      }
      print line
      exit
    }
    after_in_command { command = line; after_in_command = 0 }
    line ~ /^In command -$/ { after_in_command = 1; command = "" }
  ' "$1"
}
FIRST_ERROR="$(first_error "${LOG_FILE}")"
if [[ "${SQLCL_EXIT}" -eq 0 && -n "${FIRST_ERROR}" ]]; then
  SQLCL_EXIT=1
fi

# A session that ends early without an error line, such as SQLcl's "Substitution cancelled" for an
# undefined variable, never reaches run_end.sql. Only a line that starts with "[RUN] END " and ends
# with this run's run= field counts, so neither an echoed command nor a script's own output can match.
has_run_end() {
  awk -v want="run=${RUN_TOKEN}" '
    { line = $0; sub(/[ \t\r]+$/, "", line) }
    index(line, "[RUN] END ") == 1 {
      n = split(line, f, " ")
      if (f[n] == want) { found = 1; exit }
    }
    END { exit found ? 0 : 1 }
  ' "$1"
}
if has_run_end "${LOG_FILE}"; then
  HAS_RUN_END="yes"
else
  HAS_RUN_END="no"
  if [[ "${SQLCL_EXIT}" -eq 0 ]]; then
    SQLCL_EXIT=1
  fi
fi

# Append the final execution status to the log and console summary.
if [[ "${SQLCL_EXIT}" -eq 0 ]]; then
  STATUS="SUCCESS"
else
  STATUS="FAILURE"
fi

cat >>"${LOG_FILE}" <<EOF2
[OUTCOME]
STATUS=${STATUS}
SQLCL_EXIT=${SQLCL_EXIT}

[INFO] SQLCL_EXIT=${SQLCL_EXIT}
[INFO] END
EOF2

# The failed step is the latest [STEP] BEGIN with no matching END (spec Section 9.2). Only lines that
# end with this run's run= field count.
failed_step() {
  awk -v want="run=${RUN_TOKEN}" '
    {
      line = $0
      sub(/[ \t\r]+$/, "", line)
      n = split(line, f, " ")
      if (f[n] != want) {
        next
      }
    }
    index(line, "[STEP] BEGIN ") == 1 {
      path = line
      sub(/^\[STEP\] BEGIN /, "", path)
      sub(/ [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[^ ]* depth=[0-9]+.*$/, "", path)
      open_steps[++depth] = path
      next
    }
    index(line, "[STEP] END ") == 1 {
      if (depth > 0) {
        depth--
      }
    }
    END {
      if (depth > 0) {
        print open_steps[depth]
      }
    }
  ' "$1"
}

if [[ "${STATUS}" = "SUCCESS" ]]; then
  echo "[INFO] SUCCESS"
else
  echo "[ERROR] FAILURE"
  if [[ "${RUN_MODE}" = "tree" ]]; then
    FAILED_STEP="$(failed_step "${LOG_FILE}")"
    echo "[ERROR] failed step: ${FAILED_STEP:-none}"
  fi
  if [[ -n "${FIRST_ERROR}" ]]; then
    echo "[ERROR] first error: ${FIRST_ERROR}"
  elif [[ "${HAS_RUN_END}" = "no" ]]; then
    echo "[ERROR] first error: no [RUN] END line"
  else
    echo "[ERROR] first error: SQLcl exited ${SQLCL_EXIT}"
  fi
  echo "[ERROR] log: ${LOG_REL}"
fi
echo "[INFO] SQLCL_EXIT=${SQLCL_EXIT}"

if declare -F db_history_store_run >/dev/null 2>&1 && command -v sqlite3 >/dev/null 2>&1; then
  if "${PROJECT_ROOT}/bin/db-history-init.sh" --schema-only >/dev/null 2>&1; then
    LOG_SHA256="$(db_history_hash_file "${LOG_FILE}")"
    KEY_ERRORS="$(grep -E '(^ORA-[0-9]+|^PLS-[0-9]+|^SP2-|^SQL Error: (ORA|PLS|SP2)-[0-9]|^Unknown Command|^Unknown connection\b)' "${LOG_FILE}" 2>/dev/null | head -5 | tr '\n' ' ' || true)"
    ACTION_EXCERPT="$(
      awk '
        /^\[ACTION\]$/ { inside = 1; next }
        /^\[OUTCOME\]$/ { exit }
        inside && NF {
          print
          count++
          if (count == 3) {
            exit
          }
        }
      ' "${LOG_FILE}" | tr '\n' ' ' | cut -c1-240
    )"
    SUMMARY="${SCRIPT_ARG} ${STATUS} on ${ENV_NAME} at ${GIT_COMMIT}."
    if [[ -n "${KEY_ERRORS}" ]]; then
      SUMMARY="${SUMMARY} Errors: ${KEY_ERRORS}"
    fi
    if [[ -n "${ACTION_EXCERPT}" ]]; then
      SUMMARY="${SUMMARY} Excerpt: ${ACTION_EXCERPT}"
    fi
    if ! db_history_store_run \
      "${RUN_ID}" \
      "${TIMESTAMP}" \
      "${ENV_NAME}" \
      "${CONNECTION}" \
      "${SCRIPT_ARG}" \
      "${SCRIPT_PATH}" \
      "${SCRIPT_SHA256}" \
      "${GIT_COMMIT}" \
      "${GIT_DIRTY}" \
      "${STATUS}" \
      "${SQLCL_EXIT}" \
      "${INTENT_TEXT}" \
      "${SUMMARY}" \
      "${LOG_FILE}" \
      "${LOG_SHA256}"; then
      echo "[WARN] Failed to store database run history in SQLite" >&2
    fi
  else
    echo "[WARN] Failed to initialise database run history store" >&2
  fi
else
  echo "[WARN] sqlite3 unavailable; database run history was not indexed" >&2
fi

if [[ "${STATUS}" = "SUCCESS" ]]; then
  exit 0
fi
exit 1
