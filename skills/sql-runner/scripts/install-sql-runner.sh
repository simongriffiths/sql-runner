#!/usr/bin/env bash
set -euo pipefail

REPO_URL="${SQL_RUNNER_REPO_URL:-git@github.com:simongriffiths/sql-runner.git}"
TARGET_DIR=""
SOURCE_MODE="auto"

usage() {
  cat >&2 <<'EOF'
Usage: install-sql-runner.sh --target <project-root> [--source auto|local|git]
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target)
      [[ $# -ge 2 ]] || { usage; exit 2; }
      TARGET_DIR="$2"
      shift 2
      ;;
    --source)
      [[ $# -ge 2 ]] || { usage; exit 2; }
      SOURCE_MODE="$2"
      shift 2
      ;;
    *)
      usage
      exit 2
      ;;
  esac
done

if [[ -z "${TARGET_DIR}" ]]; then
  usage
  exit 2
fi

case "${SOURCE_MODE}" in
  auto|local|git)
    ;;
  *)
    echo "[ERROR] Invalid source mode: ${SOURCE_MODE}" >&2
    usage
    exit 2
    ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILL_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
LOCAL_REPO_ROOT="$(cd "${SKILL_DIR}/../.." && pwd)"
TARGET_DIR="$(cd "${TARGET_DIR}" && pwd)"

copy_from_root() {
  local source_root="$1"

  mkdir -p "${TARGET_DIR}/bin" "${TARGET_DIR}/config" "${TARGET_DIR}/examples" "${TARGET_DIR}/docs"

  # Copy only the runner's own scripts. bin/install-road-secrets.sh installs a per-user tool and
  # must never go into a project. Set modes only on the files copied, so a project's own scripts
  # in bin/ keep theirs.
  local script name
  for script in "${source_root}/bin/run-sql.sh" "${source_root}/bin/db-history-"*.sh; do
    [[ -f "${script}" ]] || { echo "[ERROR] Missing runner script: ${script}" >&2; exit 1; }
    name="$(basename "${script}")"
    cp "${script}" "${TARGET_DIR}/bin/${name}"
    chmod +x "${TARGET_DIR}/bin/${name}"
  done
  mkdir -p "${TARGET_DIR}/bin/sql"
  cp "${source_root}/bin/sql/"*.sql "${source_root}/bin/sql/guard.sh" "${source_root}/bin/sql/query.sh" "${TARGET_DIR}/bin/sql/"
  chmod +x "${TARGET_DIR}/bin/sql/guard.sh" "${TARGET_DIR}/bin/sql/query.sh"

  local file
  for file in config/connections.conf.example docs/publishing-checklist.md; do
    if [[ ! -f "${TARGET_DIR}/${file}" ]]; then
      cp "${source_root}/${file}" "${TARGET_DIR}/${file}"
    else
      echo "[INFO] Preserved existing ${file}"
    fi
  done
  cp "${source_root}/examples/verify-connection.sql" "${TARGET_DIR}/examples/verify-connection.sql"

  if [[ ! -f "${TARGET_DIR}/config/connections.conf" ]]; then
    cp "${source_root}/config/connections.conf.example" "${TARGET_DIR}/config/connections.conf"
    echo "[INFO] Created config/connections.conf from example; edit connection names before running SQL"
  else
    echo "[INFO] Preserved existing config/connections.conf"
  fi

  road_secrets_pointer
}

# road-secrets is a per-user tool installed once per Mac, never into a project
# (road-secrets spec Section 4). Only say where to get it if it is missing.
road_secrets_pointer() {
  if [[ ! -x "${HOME}/.local/bin/road-secrets" ]]; then
    echo "[INFO] road-secrets is not installed; to manage dev and test passwords, run bin/install-road-secrets.sh from a sql-runner checkout"
  fi
}

has_local_runner_source() {
  [[ -f "${LOCAL_REPO_ROOT}/bin/run-sql.sh" && -f "${LOCAL_REPO_ROOT}/config/connections.conf.example" ]]
}

if [[ "${SOURCE_MODE}" != "git" ]] && has_local_runner_source; then
  copy_from_root "${LOCAL_REPO_ROOT}"
  echo "[INFO] Installed sql-runner from local checkout: ${LOCAL_REPO_ROOT}"
  exit 0
fi

if [[ "${SOURCE_MODE}" = "local" ]]; then
  echo "[ERROR] Local sql-runner source files were not found near this skill" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/sql-runner-install.XXXXXX")"
trap 'rm -rf "${TMP_DIR}"' EXIT

git clone --depth 1 "${REPO_URL}" "${TMP_DIR}/sql-runner" >/dev/null
copy_from_root "${TMP_DIR}/sql-runner"
echo "[INFO] Installed sql-runner from ${REPO_URL}"
