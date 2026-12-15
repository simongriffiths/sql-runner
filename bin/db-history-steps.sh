#!/usr/bin/env bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=bin/db-history-common.sh
source "${PROJECT_ROOT}/bin/db-history-common.sh"

usage() {
  cat >&2 <<'EOF'
Usage: bin/db-history-steps.sh <run_id>
EOF
}

[[ $# -eq 1 ]] || { usage; exit 2; }

db_history_require_db

if ! db_history_steps_available; then
  echo "[ERROR] History store has no steps table: ${DB_HISTORY_FILE}" >&2
  echo "[ERROR] Run bin/db-history-init.sh --rebuild to add it" >&2
  exit 2
fi

RUN_ID_SQL="$(db_history_quote "$1")"
MATCH_COUNT="$(sqlite3 "${DB_HISTORY_FILE}" "select count(*) from runs where run_id = ${RUN_ID_SQL};")"

if [[ "${MATCH_COUNT}" = "0" ]]; then
  PREFIX_SQL="$(db_history_quote "$1%")"
  MATCH_COUNT="$(sqlite3 "${DB_HISTORY_FILE}" "select count(*) from runs where run_id like ${PREFIX_SQL};")"
  if [[ "${MATCH_COUNT}" = "1" ]]; then
    RUN_ID_SQL="(select run_id from runs where run_id like ${PREFIX_SQL} limit 1)"
  else
    echo "[ERROR] Run not found or prefix is ambiguous: $1" >&2
    exit 1
  fi
fi

STEP_COUNT="$(sqlite3 "${DB_HISTORY_FILE}" "select count(*) from steps where run_id = ${RUN_ID_SQL};")"
if [[ "${STEP_COUNT}" = "0" ]]; then
  echo "[INFO] Run has no recorded steps: $1"
  exit 0
fi

# The script path is indented two spaces for each level below the root.
sqlite3 -header -column "${DB_HISTORY_FILE}" <<SQL
select
    seq,
    depth,
    status,
    began_at,
    elapsed_s,
    substr('                                        ', 1, 2 * (depth - 1)) || script as script
from steps
where run_id = ${RUN_ID_SQL}
order by seq;
SQL
