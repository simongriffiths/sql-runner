An auditable SQLcl runner for Oracle projects: every run is logged with its stated intent and indexed into a searchable SQLite history. It is upstream of the copies installed in other repos as `skills/sql-runner`.

The rules for this file are in `road-atlas/patterns/SPEC.md`. Check it with
`../road-atlas/bin/check-patterns.sh .`

These entries are the canonical ones for the runner. Repos that hold an installed copy, such as
road-kit (`run-sql-with-history`), point here rather than describing the runner again.

## Deployment and tooling

### Audited SQLcl run wrapper
- **Slug:** sqlcl-audited-run
- **Summary:** `run-sql.sh` runs one SQL script through a saved SQLcl connection, chosen by a logical environment name, so no password appears in the repo or on the command line. It stops on the first SQL or OS error with a rollback and exits with failure (never `sql.sqlcode`, whose low 8 bits can be 0), fails any run whose log has an `ORA-`, `PLS-` or `SP2-` line, checks `USER_ERRORS` afterwards so compile errors land in the same log, and writes a log recording the script hash, git commit and whether the working tree was dirty.
- **Location:** `bin/run-sql.sh`, `config/connections.conf.example`, `examples/verify-connection.sql`, `README.md`
- **Status:** in-use
- **Notes:** Running against `prod` also needs `ALLOW_PROD_SQL=yes`. The log file is the source of truth; the SQLite history (`sqlite-run-history`) is built from it. Installed copies live in road-kit, road-cal, road-blogger and quorate. aida runs an older fork in its own `bin/` (road-atlas ledger L-02).

### INTENT block in each SQL script
- **Slug:** sql-intent-block
- **Summary:** Each SQL script opens with a comment block giving its purpose, approach, reason, expected objects, risk and what earlier history was checked. The runner copies the block into the run log and the history record, so a later reader can see why a script was run, not only what it did.
- **Location:** `bin/run-sql.sh`, `bin/db-history-init.sh`, `skills/sql-runner/SKILL.md`
- **Status:** in-use
- **Notes:** The block runs from `-- INTENT:` to `-- END INTENT`. A script without one still runs; the intent is recorded as empty.

### Run history rebuilt from log files
- **Slug:** sqlite-run-history
- **Summary:** A SQLite database indexes every run: environment, script, status, git commit, intent, and a summary holding the first Oracle errors. It also stores a hash of the log file. It can be dropped and rebuilt at any time from the log files, which stay the record.
- **Location:** `bin/db-history-init.sh`, `bin/db-history-common.sh`, `bin/run-sql.sh`
- **Status:** in-use
- **Notes:** If `sqlite3` is missing the run still succeeds and logs a warning. Searches are in `run-history-search`.

### Searching run history before a retry
- **Slug:** run-history-search
- **Summary:** Small commands search the run history by task description, script or object name, failure text or git commit, and show a full run record. Agents search before writing or rerunning SQL, so they don't repeat an approach that already failed.
- **Location:** `bin/db-history-similar.sh`, `bin/db-history-script.sh`, `bin/db-history-failures.sh`, `bin/db-history-commit.sh`, `bin/db-history-recent.sh`, `bin/db-history-show.sh`
- **Status:** in-use
- **Notes:** Description search uses SQLite full-text search ranked by relevance, and falls back to plain `LIKE` matching when full-text search isn't compiled in.

### Guard against running from the upstream checkout
- **Slug:** source-repo-run-guard
- **Summary:** The runner refuses to run project SQL when it is the upstream sql-runner checkout itself, detected by its skill file and its git remote. Logs and history are written beside the runner, so running another project's SQL from here would put that project's audit trail in the wrong repo.
- **Location:** `bin/run-sql.sh`, `skills/sql-runner/references/workflow.md`
- **Status:** in-use
- **Notes:** Scripts under `examples/` are allowed. `SQL_RUNNER_ALLOW_SOURCE_REPO_RUN=yes` overrides it for maintenance of this repo.

### Installer into another repo
- **Slug:** sql-runner-installer
- **Summary:** Copies the runner scripts, the example connection map and the smoke-test script into a target repo, either from a local checkout or from a shallow clone of GitHub. An existing `config/connections.conf` is kept.
- **Location:** `skills/sql-runner/scripts/install-sql-runner.sh`, `skills/sql-runner/references/workflow.md`
- **Status:** in-use
- **Notes:** Updating is the same command: it overwrites `bin/*.sh`, so local edits to an installed copy are lost. It does not copy `skills/sql-runner` itself.

### Agent skill for the runner
- **Slug:** sql-runner-agent-skill
- **Summary:** A skill that tells coding agents to run SQL only through the project's own runner, to search history first, to add an INTENT block, and to get explicit confirmation before touching production. It also carries Codex agent settings.
- **Location:** `skills/sql-runner/SKILL.md`, `skills/sql-runner/references/workflow.md`, `skills/sql-runner/agents/openai.yaml`, `skills/sql-runner/scripts/install-sql-runner.sh`
- **Status:** in-use
- **Notes:** A model for packaging any repo tool as an agent skill: core rule, step-by-step workflow, command list, and a longer reference read only when needed.

## Testing

### Offline tests without a database
- **Slug:** sql-runner-offline-tests
- **Summary:** `make test` checks shell syntax, runs ShellCheck when installed, builds the history schema, rebuilds the history from a fixture log, runs each search command, and checks the runner's error paths with a stub in place of SQLcl. None of it needs Oracle.
- **Location:** `Makefile`, `test/run-offline-tests.sh`, `test/fixtures/logs/dev/runs/20260101_010203_sample_success_123.log`
- **Status:** in-use
