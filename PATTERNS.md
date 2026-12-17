An auditable SQLcl runner for Oracle projects: every run is logged and indexed into a searchable SQLite history. The current release is tag `v2.0.2`. It is upstream of the copies installed in other repos as `skills/sql-runner`.

The rules for this file are in `road-atlas/patterns/SPEC.md`. Check it with
`../road-atlas/bin/check-patterns.sh .`

These entries are the canonical ones for the runner. Repos that hold an installed copy, such as
road-kit (`run-sql-with-history`), point here rather than describing the runner again.

## Deployment and tooling

### Audited SQLcl run wrapper
- **Slug:** sqlcl-audited-run
- **Summary:** `run-sql.sh` runs one SQL script in one `sql /nolog` session, through a saved SQLcl connection chosen by a logical environment name, so no password appears in the repo or on the command line. The session is built from small files in `bin/sql/`. It stops on the first SQL or OS error with a rollback and exits with failure (never `sql.sqlcode`, whose low 8 bits can be 0). It fails any run whose log has an `ORA-`, `PLS-`, `SP2-`, `Unknown connection` or `Unknown Command` line, and any run that leaves an invalid object. Before the script it reports objects that are already invalid, without failing, and marks them if they are still invalid at the end. The log records the script hash, git commit and whether the working tree was dirty.
- **Location:** `bin/run-sql.sh`, `bin/sql/session.sql`, `bin/sql/connect.sql`, `bin/sql/check_invalid.sql`, `config/connections.conf.example`, `examples/verify-connection.sql`, `README.md`
- **Status:** in-use
- **Notes:** An environment named `prod` or `prod_*`, or any environment in a map that holds `protected=yes`, also needs `ALLOW_PROD_SQL=yes`. Every connect goes through the connection guard (`sqlcl-connection-guard`). The log file is the source of truth; the SQLite history (`sqlite-run-history`) is built from it. Installed copies live in road-kit, road-cal, road-blogger and quorate. road-kit has `v2.0.2` and ai-live-hub has `v2.0.1`. road-cal, road-blogger and quorate have v1. aida runs an older fork in its own `bin/` (road-atlas ledger L-02).

### Connection guard inside a SQLcl session
- **Slug:** sqlcl-connection-guard
- **Summary:** Every connect in a session, including one a driver makes, goes through `@bin/sql/connect`. It first runs a shell guard through `host`, which allows only saved connections listed in the repository's connection map and refuses protected ones without `ALLOW_PROD_SQL=yes`. The guard writes a small SQL file that the session runs, so a refusal ends the session before the connect. `connect` then disconnects, connects, and checks that the database name is the map's `expect_db`, or ends with `_` and `expect_db`, ignoring case.
- **Location:** `bin/sql/guard.sh`, `bin/sql/connect.sql`, `bin/sql/abort.sql`, `bin/sql/connected.sql`, `bin/sql/query.sh`, `bin/run-sql.sh`, `test/run-db-tests.sh`
- **Status:** experimental
- **Notes:** SQLcl runs a `host` command in the directory of the script that calls it, so the guard is started from SQLcl's `_PWD`, the project root. SQLcl expands `$NAME` from the environment in an `@` path, which is how `connect` finds the guard file for its run. SQLcl does not end the session after a failed connect, so `connect` presets a substitution variable to `bin/sql/abort` and a query that needs a session sets it to `bin/sql/connected`, then runs the file it names. Added in `v2.0.0`. In `v2.0.1` the database match became exact: `v2.0.0` accepted any database name that contained `expect_db`, so `ADBDEMO` passed on adbdemo02. Specified in `spec/run-sql-v2-minimal.md` Section 3.6.

### Query mode for values and secrets
- **Slug:** sqlcl-query-mode
- **Summary:** `bin/run-sql.sh --query` runs SQL from standard input or a file and prints its output for the caller, so a shell script can read a value with `$(...)` without calling `sql -S -name` directly. It runs the connection guard in the shell before SQLcl starts, then connects through `@bin/sql/connect`, so the map, `ALLOW_PROD_SQL` and `expect_db` apply. A marker line splits the output: the connect lines go to standard error and the caller's output to standard output unchanged. It writes no log, no run history and no temporary file holding the SQL, its arguments or its output.
- **Location:** `bin/sql/query.sh`, `bin/run-sql.sh`, `test/run-offline-tests.sh`, `test/run-db-tests.sh`, `README.md`
- **Status:** experimental
- **Notes:** The first lines of `run-sql.sh` hand over to `query.sh` before the run id or log exist. `query.sh` refuses to run unless `run-sql.sh` started it. Arguments after `--` reach the SQL as `&1` and so on: `@<file> <args>` for a script, `define` lines for standard input. They must never carry a secret, because `ps` shows them. An output line that matches the runner's failure rule fails the command unless `--allow-errors` is given. Specified in `spec/run-sql-v2-minimal.md` Section 3.7.

### INTENT block in each SQL script
- **Slug:** sql-intent-block
- **Summary:** Each SQL script opens with a comment block giving its purpose, approach, reason, expected objects, risk and what earlier history was checked. The runner copies the block into the run log and the history record, so a later reader can see why a script was run, not only what it did.
- **Location:** `bin/run-sql.sh`, `bin/db-history-init.sh`, `skills/sql-runner/SKILL.md`
- **Status:** superseded
- **Notes:** Replaced by `sql-driver-step-lines`. Since run-sql v2 the runner no longer copies the block, and the `intent` column is empty for new runs. The block ran from `-- INTENT:` to `-- END INTENT`.

### Driver with BEGIN and END step lines
- **Slug:** sql-driver-step-lines
- **Summary:** A driver script lists `@` calls in order and brackets each one with `@bin/sql/log BEGIN <file>` and `@bin/sql/log END <file>`, so a whole tree runs in one SQLcl session. The log shows which file produced each piece of output and when it started and finished. On failure the runner names the last `BEGIN` without an `END` as the failed step.
- **Location:** `bin/sql/log.sql`, `bin/run-sql.sh`, `skills/sql-runner/SKILL.md`
- **Status:** in-use
- **Notes:** The call to `log.sql` must be its own line with the file name written out. Specified in `spec/run-sql-v2-minimal.md` Section 4.1.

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
- **Summary:** Copies `bin/run-sql.sh`, `bin/db-history-*.sh`, `bin/sql/`, the example connection map and the smoke-test script into a target repo, either from a local checkout or from a shallow clone of GitHub. An existing `config/connections.conf` is kept. Since `v2.0.1`, an existing `config/connections.conf.example` and `docs/publishing-checklist.md` are kept too.
- **Location:** `skills/sql-runner/scripts/install-sql-runner.sh`, `skills/sql-runner/references/workflow.md`
- **Status:** in-use
- **Notes:** Updating is the same command. It overwrites the files it copies, so local edits to them are lost; a repo's other `bin/` files are left alone. It does not copy `skills/sql-runner` itself. It has no option to choose a tag: to pin a release, clone sql-runner at the tag and run that clone's installer with `--source local`.

### Agent skill for the runner
- **Slug:** sql-runner-agent-skill
- **Summary:** A skill that tells coding agents to run SQL only through the project's own runner, to search history first, to wrap the files of a run in a driver with step lines, and to get explicit confirmation before touching production. It also carries Codex agent settings.
- **Location:** `skills/sql-runner/SKILL.md`, `skills/sql-runner/references/workflow.md`, `skills/sql-runner/agents/openai.yaml`, `skills/sql-runner/scripts/install-sql-runner.sh`
- **Status:** in-use
- **Notes:** A model for packaging any repo tool as an agent skill: core rule, step-by-step workflow, command list, and a longer reference read only when needed.

## Testing

### Offline tests without a database
- **Slug:** sql-runner-offline-tests
- **Summary:** `make test` checks shell syntax, runs ShellCheck when installed, builds the history schema, rebuilds the history from a fixture log, runs each search command, and checks the runner's error paths with a stub in place of SQLcl. None of it needs Oracle.
- **Location:** `Makefile`, `test/run-offline-tests.sh`, `test/fixtures/logs/dev/runs/20260101_010203_sample_success_123.log`
- **Status:** in-use
