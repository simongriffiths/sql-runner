#!/usr/bin/env bash
# Connection guard (spec Section 3.6.1). bin/sql/connect.sql runs it in the project root before each
# connect. It writes tmp/guard_<run id>.sql, which connect.sql runs: GUARD OK and the expected
# database, or GUARD REFUSED and exit failure.
set -euo pipefail

CONN="${1:-}"
MAP="${SQL_RUNNER_CONFIG:-config/connections.conf}"
OUT="tmp/guard_${SQL_RUNNER_RUN_ID:-}.sql"
mkdir -p tmp

# Print "protected|expect_db|environments that map to CONN". Settings lines are not connections.
summary() {
  awk -F= -v conn="${CONN}" '/^[[:space:]]*($|#)/ { next }
    { k = $1; v = substr($0, index($0, "=") + 1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", k); gsub(/^[[:space:]]+|[[:space:]]+$/, "", v) }
    k == "protected" { prot = v; next }
    k == "expect_db" { db = v; next }
    v == conn && conn != "" { envs = envs " " k }
    END { print prot "|" db "|" envs }' "${MAP}"
}

REASON=""
if [[ ! -f "${MAP}" ]]; then
  REASON="connection map not found: ${MAP}"
else
  IFS='|' read -r PROTECTED EXPECT_DB ENVS < <(summary)
  [[ -n "${EXPECT_DB}" ]] || echo "[WARN] no expect_db in ${MAP}"
  if [[ -z "${ENVS}" ]]; then
    REASON="not in ${MAP}"
  elif [[ "${PROTECTED}" = "yes" || " ${ENVS} " =~ \ prod(_[^ ]*)?\  ]] && [[ "${ALLOW_PROD_SQL:-}" != "yes" ]]; then
    REASON="protected; set ALLOW_PROD_SQL=yes"
  fi
fi

if [[ -z "${REASON}" ]]; then
  printf 'prompt [INFO] GUARD OK %s\ndefine expect_db = "%s"\n' "${CONN}" "${EXPECT_DB}" >"${OUT}"
else
  printf 'prompt [ERROR] GUARD REFUSED %s: %s\nexit failure\n' "${CONN}" "${REASON}" >"${OUT}"
fi
