#!/usr/bin/env bash
set -euo pipefail

# Builds road-secrets and installs it for the current user (road-secrets spec Section 10).
#
# road-secrets keeps database, app-user and API-key secrets in the login keychain. Each Keychain item trusts
# exactly one program, ~/.local/bin/road-secrets, so the binary lives at that fixed path, outside
# every repository. It is never copied into a project.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PACKAGE_DIR="${REPO_ROOT}/tools/road-secrets"
INSTALL_DIR="${HOME}/.local/bin"
TARGET="${INSTALL_DIR}/road-secrets"

# 1. Swift.
if ! command -v swift >/dev/null 2>&1 || ! swift --version >/dev/null 2>&1; then
  echo "[ERROR] Swift not found. Install Apple's Xcode Command Line Tools with: xcode-select --install" >&2
  exit 1
fi

# 2. Build, with the commit and build time baked in for --version. The script retries the
# toolchain's intermittent "plugin for module ... not found" failure.
echo "[INFO] Building road-secrets (tools/road-secrets/scripts/build-release.sh)"
BUILT="$("${PACKAGE_DIR}/scripts/build-release.sh" | tail -n 1)"
if [[ ! -x "${BUILT}" ]]; then
  echo "[ERROR] Build finished but ${BUILT} was not found" >&2
  exit 1
fi

# 3. Install.
mkdir -p "${INSTALL_DIR}"
cp "${BUILT}" "${TARGET}.new"
chmod 755 "${TARGET}.new"
mv -f "${TARGET}.new" "${TARGET}"
echo "[INFO] Installed ${TARGET}: $("${TARGET}" --version)"

# 4. PATH.
case ":${PATH}:" in
  *":${INSTALL_DIR}:"*) ;;
  *)
    echo "[WARN] ${INSTALL_DIR} is not on PATH. Add this line to ~/.zshrc:"
    # shellcheck disable=SC2016
    echo '  export PATH="$HOME/.local/bin:$PATH"'
    ;;
esac

# 5. road-atlas.
ATLAS="${ROAD_ATLAS:-${HOME}/Projects/road-atlas}"
if [[ ! -f "${ATLAS}/environments.conf" || ! -f "${ATLAS}/databases.conf" ]]; then
  echo "[WARN] road-atlas not found at ${ATLAS}. add, set, sync and check need it for most entries."
  echo "[WARN] Set ROAD_ATLAS to the road-atlas checkout, for example in ~/.zshrc."
fi

# 6. init: checks that the login keychain works for this binary.
"${TARGET}" init

# 7. Rebuild warning (spec Section 9.2).
cat <<'WARN'
[WARN] Every rebuild gives road-secrets a new identity. Afterwards, the first read of each
[WARN] Keychain item shows an "Always Allow" prompt on this Mac's screen. Click Always Allow
[WARN] once per item. Do not rebuild just before leaving an unattended run: the run would
[WARN] stop at the first prompt.
WARN

# 8. Entries under version 1 names (spec Section 5.8).
V1_COUNT="$("${TARGET}" list | grep -c '^road/' || true)"
if [[ "${V1_COUNT}" -gt 0 ]]; then
  echo "[WARN] ${V1_COUNT} entries still have version 1 names (road/...). get and copy still work on them."
  echo "[WARN] Give each a version 2 name with: road-secrets rename <old-key> <new-key>"
  echo "[WARN] See spec/road-secrets-spec.md, Section 15, item 1, for the names to use."
fi
