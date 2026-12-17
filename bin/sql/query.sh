#!/usr/bin/env bash
# Query mode (spec Section 3.7). bin/run-sql.sh --query hands over to this script. It runs SQL through
# the connection guard and prints the output for the caller. It writes no log, no run history and no
# temporary file holding the SQL, its arguments or its output: they pass through pipes only.
set -euo pipefail

if [[ "${SQL_RUNNER_ENTRY:-}" != "run-sql" ]]; then
  echo "[ERROR] use bin/run-sql.sh --query" >&2
  exit 2
fi

usage() {
  echo "Usage: bin/run-sql.sh --query (--env <name> | --connection <saved connection>) [--script <file.sql>] [--allow-errors] [-- <args>]" >&2
  exit 2
}

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SQLCL_BIN="${SQLCL_BIN:-sql}"
export SQL_RUNNER_CONFIG="${SQL_RUNNER_CONFIG:-${ROOT}/config/connections.conf}"
ENV_NAME="" CONN="" SCRIPT="" ALLOW_ERRORS=no

while [[ $# -gt 0 ]]; do
  case "$1" in --env | --connection | --script) [[ $# -ge 2 ]] || usage ;; esac
  case "$1" in
    --env) ENV_NAME="$2"; shift 2 ;;
    --connection) CONN="$2"; shift 2 ;;
    --script) SCRIPT="$2"; shift 2 ;;
    --allow-errors) ALLOW_ERRORS=yes; shift ;;
    --) shift; break ;;
    *) usage ;;
  esac
done
if [[ -z "${ENV_NAME}${CONN}" || ( -n "${ENV_NAME}" && -n "${CONN}" ) ]]; then usage; fi

# --env maps to a saved connection with the rule bin/run-sql.sh uses. Settings lines are not environments.
if [[ -n "${ENV_NAME}" ]]; then
  CONN="$(awk -F= -v env="${ENV_NAME}" '/^[[:space:]]*($|#)/ { next }
    { k = $1; v = substr($0, index($0, "=") + 1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", k); gsub(/^[[:space:]]+|[[:space:]]+$/, "", v) }
    k == env && k != "protected" && k != "expect_db" { print v; exit }' "${SQL_RUNNER_CONFIG}" 2>/dev/null || true)"
  [[ -n "${CONN}" ]] || { echo "[ERROR] Unknown environment: ${ENV_NAME} in ${SQL_RUNNER_CONFIG}" >&2; exit 2; }
fi

if [[ -n "${SCRIPT}" ]]; then
  [[ "${SCRIPT}" = /* ]] || SCRIPT="${ROOT}/${SCRIPT}"
  [[ -f "${SCRIPT}" ]] || { echo "[ERROR] SQL script not found: ${SCRIPT}" >&2; exit 2; }
fi

# Each argument becomes "&1", "&2" and so on, in double quotes, so it cannot hold a double quote.
ARGS="" DEFINES="" N=0
for ARG in "$@"; do
  [[ "${ARG}" != *'"'* && "${ARG}" != *$'\n'* ]] || { echo "[ERROR] an argument holds a double quote or a new line" >&2; exit 2; }
  N=$((N + 1))
  ARGS="${ARGS} \"${ARG}\""
  DEFINES="${DEFINES}define ${N} = \"${ARG}\""$'\n'
done

# The guard runs in the shell first, so a refused connection never starts SQLcl.
cd "${ROOT}"
export SQL_RUNNER_RUN_ID="query_$$"
GUARD_FILE="${ROOT}/tmp/guard_${SQL_RUNNER_RUN_ID}.sql"
trap 'rm -f "${GUARD_FILE}"' EXIT
bin/sql/guard.sh "${CONN}" >&2
if grep -q '^prompt \[ERROR\] GUARD REFUSED' "${GUARD_FILE}"; then
  sed -n 's/^prompt //p' "${GUARD_FILE}" >&2
  exit 2
fi

# The same failure rule as bin/run-sql.sh (spec Section 3.3), with awk's form of \b.
export PATTERN='^(SQL Error: )?(ORA|PLS|SP2)-[0-9]|^Unknown connection([^[:alnum:]_]|$)|^Unknown Command|^\[ERROR\] (GUARD REFUSED|CONNECT FAILED)'
export MARKER="[SQL_RUNNER_QUERY_OUTPUT]" ALLOW_ERRORS

# Send the session through a pipe. connect.sql leaves timing and verify on; verify would print the SQL
# lines that use &1, and the direct calls this replaces had timing off.
session() {
  printf '%s\n' 'whenever oserror exit failure' 'whenever sqlerror exit failure rollback' \
    "@bin/sql/connect ${CONN}" 'set define on verify off timing off'
  # With --allow-errors the caller's SQL carries on after an error. It is set after the connect, so a
  # failed connect or expect_db check still ends the session before the marker.
  [[ "${ALLOW_ERRORS}" = no ]] || echo 'whenever sqlerror continue none'
  if [[ -n "${SCRIPT}" ]]; then
    printf '%s\n' "prompt ${MARKER}" "@\"${SCRIPT}\"${ARGS}"
  else
    printf '%s' "${DEFINES}"
    printf '%s\n' "prompt ${MARKER}"
    cat
  fi
  printf '\nexit\n'
}

# Lines before the marker go to standard error, lines after it to standard output unchanged.
set +e
session | "${SQLCL_BIN}" -S /nolog 2>&1 | awk '
  !seen && $0 == ENVIRON["MARKER"] { seen = 1; next }
  { if (seen) print; else print > "/dev/stderr" }
  first == "" && $0 ~ ENVIRON["PATTERN"] { first = $0 }
  END {
    if (seen && (first == "" || ENVIRON["ALLOW_ERRORS"] == "yes")) exit 0
    print "[ERROR] first error: " (first != "" ? first : "the session ended before the query ran") > "/dev/stderr"
    exit 1
  }'
CODES=("${PIPESTATUS[@]}")
set -e

if [[ "${CODES[1]}" -ne 0 || "${CODES[2]}" -ne 0 ]]; then
  [[ "${CODES[2]}" -ne 0 ]] || echo "[ERROR] SQLcl exited with code ${CODES[1]}" >&2
  exit "$([[ "${CODES[1]}" -ne 0 ]] && echo "${CODES[1]}" || echo 1)"
fi
