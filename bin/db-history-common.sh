#!/usr/bin/env bash

DB_HISTORY_BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${DB_HISTORY_BIN_DIR}/.." && pwd)"
DB_HISTORY_FILE="${DB_HISTORY_FILE:-${PROJECT_ROOT}/.codex/db-history.sqlite}"

db_history_require_sqlite() {
  if ! command -v sqlite3 >/dev/null 2>&1; then
    echo "[ERROR] sqlite3 is required for database history queries" >&2
    exit 127
  fi
}

db_history_require_db() {
  db_history_require_sqlite
  if [[ ! -f "${DB_HISTORY_FILE}" ]]; then
    echo "[ERROR] History store not found: ${DB_HISTORY_FILE}" >&2
    echo "[ERROR] Run bin/db-history-init.sh --rebuild to index existing logs" >&2
    exit 2
  fi
}

db_history_limit() {
  local limit="${1:-20}"
  if [[ ! "${limit}" =~ ^[0-9]+$ ]] || [[ "${limit}" -lt 1 ]]; then
    echo "[ERROR] Limit must be a positive integer: ${limit}" >&2
    exit 2
  fi
  printf '%s' "${limit}"
}

db_history_quote() {
  local value="${1-}"
  value="$(printf '%s' "${value}" | sed "s/'/''/g")"
  printf "'%s'" "${value}"
}

db_history_like() {
  local value="${1-}"
  value="$(printf '%s' "${value}" | sed "s/'/''/g")"
  printf "'%%%s%%'" "${value}"
}

db_history_hash_file() {
  local file="$1"
  if [[ ! -f "${file}" ]]; then
    printf ''
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "${file}" | awk '{print $1}'
  elif command -v sha256sum >/dev/null 2>&1; then
    sha256sum "${file}" | awk '{print $1}'
  else
    printf ''
  fi
}

# db_history_error_lines <log_file>: prints the first five error lines of a log, for the run summary.
# The runner and --rebuild both use it, so a run's summary is the same either way. These are the
# lines the runner's FAILURE rule treats as errors: ORA-, PLS- or SP2-, "SQL Error: " before one of
# those, "Unknown Command" and "Unknown connection".
db_history_error_lines() {
  grep -E '(^ORA-[0-9]+|^PLS-[0-9]+|^SP2-|^SQL Error: (ORA|PLS|SP2)-[0-9]|^Unknown Command|^Unknown connection\b)' "$1" 2>/dev/null |
    head -5 || true
}

db_history_fts_available() {
  [[ -f "${DB_HISTORY_FILE}" ]] || return 1
  sqlite3 "${DB_HISTORY_FILE}" "select 1 from sqlite_master where type = 'table' and name = 'runs_fts';" 2>/dev/null | grep -q 1
}

db_history_normalize_fts_query() {
  printf '%s' "$*" |
    tr -cs '[:alnum:]_' ' ' |
    awk '{
      for (i = 1; i <= NF; i++) {
        if (i > 1) {
          printf " OR "
        }
        printf "%s", $i
      }
    }'
}

db_history_steps_available() {
  [[ -f "${DB_HISTORY_FILE}" ]] || return 1
  sqlite3 "${DB_HISTORY_FILE}" "select 1 from sqlite_master where type = 'table' and name = 'steps';" 2>/dev/null | grep -q 1
}

# db_history_steps_sql <run_id> <log_file>: prints SQL that replaces the run's rows in steps with
# the steps read from the log. Only lines that start with "[STEP] BEGIN " or "[STEP] END " and end
# with run=<the run id> count (after removing ANSI codes and a trailing CR), so echoed commands and
# lines a script prints itself are skipped. In the run= field, any character of the run id other
# than a letter, digit, "_", "." or "-" is "_", as bin/run-sql.sh writes it. seq is the BEGIN
# order. An END closes the latest open BEGIN with the same path and depth. A step with no END did not
# finish: it is "failed", in a FAILURE run and, should one occur, in a SUCCESS run.
db_history_steps_sql() {
  local run_id="$1"
  local log_file="$2"

  awk -v run_id="${run_id}" '
    function q(value) {
      gsub(/'"'"'/, "'"'"''"'"'", value)
      return "'"'"'" value "'"'"'"
    }
    # parse(): fills path, ts, depth, elapsed, invalid from the current line. Returns 0 when
    # the line is malformed. The fixed fields are read from the end, so a path may hold spaces.
    function parse(    n, i, f, key, val, start) {
      n = split(line, f, " ")
      depth = ""; elapsed = ""; invalid = ""; run = ""
      i = n
      while (i > 3 && index(f[i], "=") > 0) {
        key = substr(f[i], 1, index(f[i], "=") - 1)
        val = substr(f[i], index(f[i], "=") + 1)
        if (key == "depth") depth = val
        else if (key == "elapsed") elapsed = val
        else if (key == "new_invalid") invalid = val
        else if (key == "run") run = val
        else break
        i--
      }
      if (depth !~ /^[0-9]+$/ || i < 4 || run != want_run) return 0
      ts = f[i]
      path = f[3]
      for (start = 4; start < i; start++) path = path " " f[start]
      return 1
    }
    BEGIN {
      esc = sprintf("%c", 27)
      ansi = esc "\\[[0-9;?]*[A-Za-z]"
      seq = 0
      want_run = run_id
      gsub(/[^A-Za-z0-9_.-]/, "_", want_run)
      print ".bail on"
      print "begin;"
      print "delete from steps where run_id = " q(run_id) ";"
    }
    {
      line = $0
      gsub(ansi, "", line)
      sub(/[ \t\r]+$/, "", line)
      if (index(line, "[STEP] BEGIN ") == 1) {
        if (!parse()) next
        seq++
        s_path[seq] = path; s_depth[seq] = depth; s_began[seq] = ts
        s_open[seq] = 1
      } else if (index(line, "[STEP] END ") == 1) {
        if (!parse()) next
        for (k = seq; k >= 1; k--) {
          if (s_open[k] && s_path[k] == path && s_depth[k] == depth) {
            s_open[k] = 0
            s_ended[k] = ts
            sub(/s$/, "", elapsed)
            s_elapsed[k] = (elapsed ~ /^[0-9]+(\.[0-9]+)?$/) ? elapsed : ""
            s_invalid[k] = (invalid ~ /^[0-9]+$/) ? invalid : ""
            break
          }
        }
      }
    }
    END {
      for (k = 1; k <= seq; k++) {
        if (s_open[k]) {
          ended = "null"; el = "null"; inv = "null"; status = "failed"
        } else {
          ended = q(s_ended[k])
          el = (s_elapsed[k] == "") ? "null" : s_elapsed[k]
          inv = (s_invalid[k] == "") ? "null" : s_invalid[k]
          status = "ok"
        }
        print "insert into steps (run_id, seq, depth, script, began_at, ended_at, elapsed_s, new_invalid, status) values (" \
          q(run_id) ", " k ", " s_depth[k] ", " q(s_path[k]) ", " q(s_began[k]) ", " ended ", " el ", " inv ", " q(status) ");"
      }
      print "commit;"
    }
  ' "${log_file}"
}

# db_history_store_steps <run_id> <log_file>: re-indexes the run's steps. Does nothing when the
# history has no steps table. A missing log leaves the run with no steps.
db_history_store_steps() {
  local run_id="$1"
  local log_file="$2"

  db_history_steps_available || return 0
  if [[ ! -f "${log_file}" ]]; then
    sqlite3 "${DB_HISTORY_FILE}" "delete from steps where run_id = $(db_history_quote "${run_id}");"
    return
  fi
  db_history_steps_sql "${run_id}" "${log_file}" | sqlite3 "${DB_HISTORY_FILE}"
}

db_history_store_run() {
  local run_id="$1"
  local run_ts="$2"
  local env="$3"
  local connection="$4"
  local script="$5"
  local script_path="$6"
  local script_sha256="$7"
  local git_commit="$8"
  local git_dirty="$9"
  local status="${10}"
  local sqlcl_exit="${11}"
  local intent="${12}"
  local summary="${13}"
  local log_file="${14}"
  local log_sha256="${15}"

  local sqlcl_exit_sql="null"
  if [[ "${sqlcl_exit}" =~ ^-?[0-9]+$ ]]; then
    sqlcl_exit_sql="${sqlcl_exit}"
  fi

  local run_id_sql run_ts_sql env_sql connection_sql script_sql script_path_sql
  local script_sha256_sql git_commit_sql git_dirty_sql status_sql intent_sql
  local summary_sql log_file_sql log_sha256_sql

  run_id_sql="$(db_history_quote "${run_id}")"
  run_ts_sql="$(db_history_quote "${run_ts}")"
  env_sql="$(db_history_quote "${env}")"
  connection_sql="$(db_history_quote "${connection}")"
  script_sql="$(db_history_quote "${script}")"
  script_path_sql="$(db_history_quote "${script_path}")"
  script_sha256_sql="$(db_history_quote "${script_sha256}")"
  git_commit_sql="$(db_history_quote "${git_commit}")"
  git_dirty_sql="$(db_history_quote "${git_dirty}")"
  status_sql="$(db_history_quote "${status}")"
  intent_sql="$(db_history_quote "${intent}")"
  summary_sql="$(db_history_quote "${summary}")"
  log_file_sql="$(db_history_quote "${log_file}")"
  log_sha256_sql="$(db_history_quote "${log_sha256}")"

  sqlite3 "${DB_HISTORY_FILE}" <<SQL
.bail on
insert into runs (
    run_id,
    run_ts,
    env,
    connection,
    script,
    script_path,
    script_sha256,
    git_commit,
    git_dirty,
    status,
    sqlcl_exit,
    intent,
    summary,
    log_file,
    log_sha256
) values (
    ${run_id_sql},
    ${run_ts_sql},
    ${env_sql},
    ${connection_sql},
    ${script_sql},
    ${script_path_sql},
    ${script_sha256_sql},
    ${git_commit_sql},
    ${git_dirty_sql},
    ${status_sql},
    ${sqlcl_exit_sql},
    ${intent_sql},
    ${summary_sql},
    ${log_file_sql},
    ${log_sha256_sql}
)
on conflict(run_id) do update set
    run_ts = excluded.run_ts,
    env = excluded.env,
    connection = excluded.connection,
    script = excluded.script,
    script_path = excluded.script_path,
    script_sha256 = excluded.script_sha256,
    git_commit = excluded.git_commit,
    git_dirty = excluded.git_dirty,
    status = excluded.status,
    sqlcl_exit = excluded.sqlcl_exit,
    intent = excluded.intent,
    summary = excluded.summary,
    log_file = excluded.log_file,
    log_sha256 = excluded.log_sha256;
SQL

  db_history_store_steps "${run_id}" "${log_file}" || return 1

  if db_history_fts_available; then
    sqlite3 "${DB_HISTORY_FILE}" <<SQL
.bail on
delete from runs_fts
where rowid = (
    select rowid
    from runs
    where run_id = ${run_id_sql}
);

insert into runs_fts (
    rowid,
    run_id,
    script,
    script_path,
    intent,
    summary
)
select
    rowid,
    run_id,
    script,
    script_path,
    intent,
    summary
from runs
where run_id = ${run_id_sql};
SQL
  fi
}
