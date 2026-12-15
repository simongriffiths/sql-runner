# sql-runner

Small, auditable SQLcl runner for Oracle Database projects.

`sql-runner` runs project SQL scripts through saved SQLcl connections, writes structured logs under `logs/<env>/runs`, extracts an `INTENT` block from each script, and indexes run history into SQLite when `sqlite3` is available.

The log files are the source of truth. The SQLite database is only a rebuildable query surface.

## Requirements

- Bash
- `python3`, which reads the script tree before each run
- Oracle SQLcl available as `sql` on `PATH`
- `sqlite3` for searchable run history
- `git` for commit and dirty-worktree metadata
- `shellcheck` for optional linting

## Quick Start

Create or confirm a saved SQLcl connection:

```bash
sql /nolog
conn -save my_user/my_password@example_high -name my_app_dev
exit
```

Copy the example connection map and edit it:

```bash
cp config/connections.conf.example config/connections.conf
```

Example `config/connections.conf`:

```text
admin=admin
dev=my_app_dev
test=my_app_test
prod=my_app_prod
```

Run the smoke test:

```bash
bin/run-sql.sh --env dev --script examples/verify-connection.sql
```

Use debug mode when you want SQLcl output mirrored to the terminal:

```bash
bin/run-sql.sh --env dev --script examples/verify-connection.sql --log-level debug
```

Review recent history:

```bash
bin/db-history-recent.sh dev 5
```

## Configuration

By default, `bin/run-sql.sh` reads:

```text
config/connections.conf
```

Each non-comment line maps a logical environment to a saved SQLcl connection:

```text
dev=my_saved_sqlcl_connection
```

Use a different config file with:

```bash
SQL_RUNNER_CONFIG=/path/to/connections.conf bin/run-sql.sh --env dev --script examples/verify-connection.sql
```

`config/connections.conf` is ignored by git. Publish only `config/connections.conf.example`.

## Running SQL

```bash
bin/run-sql.sh --env <name> --script <file.sql> [--log-level normal|debug]
```

Production execution is guarded:

```bash
ALLOW_PROD_SQL=yes bin/run-sql.sh --env prod --script deploy/create/00_full.sql
```

The runner writes the SQLcl session to a file in a temporary folder and runs it with
`sql -name <connection> @<file>` from the project root, with nothing on standard input. SQLcl
reads files run with `@` as UTF-8, but decodes standard input as Latin-1, which breaks `¬`.

SQLcl runs without `-S`, as in v1, so the log starts with SQLcl's banner and ends with its
`Disconnected from` line. Under `-S`, SQLcl 26.3.2 ignores `set echo on`. Without it, a debug log
shows each statement of the scripts after the SQL prompt. The runner's own SQL files turn echo off
on their first line, so only that line of each shows.

The session sets:

- `whenever oserror exit failure rollback`
- `whenever sqlerror exit failure rollback`
- `set feedback on`, `set timing on`
- `set serveroutput on size unlimited`
- `set define ¬`
- `set verify on`
- `set sqlblanklines on`
- `set echo on` with `--log-level debug`, otherwise `set echo off`

Every session also runs `alter session disable parallel dml;` before the script. A script that needs parallel DML enables it itself and disables it again when it is done.

After the script runs, the session queries `USER_ERRORS` so compile errors are captured in the same log.

### Substitution variables

`¬` is the substitution character, in place of `&`, which appears too often in JSON, URLs and data.
A script refers to a value as `¬name.`. The full stop ends the name, so a value followed by a dot
needs two: `¬app_schema..items`. With `set verify on`, SQLcl prints each substituted line before and
after substitution, and that goes into the log, so never define a password, key or token.

Each environment's values go in `config/defines/<env>.sql`, which holds only `define` commands and
is tracked in git:

```sql
define app_schema = ROAD_TRACKER
define ords_alias = road-tracker
```

The session runs this file before the script. If it does not exist, the runner says so in an
`[INFO]` line and carries on. A variable also counts as defined if a script in the tree sets it
with `define name = ...`, `column ... new_value name` or `accept name`.

SQLcl does not substitute in comments in SQL and PL/SQL statements, in lines that start with `--`,
or in `rem` and `remark` lines, so the check skips those. It does substitute in the rest of a
SQLcl command line, such as `prompt`, `define`, `set` or `@`, even after `--` or inside `/* */`, so
the check reads those too.

### Tree runs

A root or phase script calls each child as a step:

```sql
@¬step. deploy/create/10_tables/items.sql
```

Step paths are relative to the project root and written out in full. The whole tree runs in one
SQLcl session, which saves a new connection for every script. `examples/tree/00_root.sql` is a
small example.

Each step prints two lines into the log, with UTC times from the database:

```text
[STEP] BEGIN deploy/create/10_tables/items.sql 2026-12-14T23:10:02.114Z depth=2 run=20261214_231002_00_full_4242
[STEP] END deploy/create/10_tables/items.sql 2026-12-14T23:10:03.402Z depth=2 elapsed=1.288s new_invalid=skipped run=20261214_231002_00_full_4242
```

The `run=` field is the run id, and the `[RUN] END` line ends with it too. The runner and the
history read only lines that carry the run's own id, so a line a script prints that looks like one
of these is ignored. Characters in the run id other than letters, digits, `_`, `.` and `-` become
`_` in this field.

A phase step's elapsed time includes its children. `new_invalid` stays `skipped` until the compile
check is built. A script run on its own is a leaf run: it is the only step. The log's `[INFO]` lines
record `RUN_MODE=tree` or `RUN_MODE=leaf`, and `TREE_SCRIPTS`, the number of scripts read.

All steps share the session, so a leaf should leave no state behind: no `connect`, no
`alter session set current_schema`, and no change to `set define` or `whenever`. The runner warns
about a leaf in a tree run that contains these. After each child, the step script sets
`set define ¬` and both `whenever` lines again.

Before connecting, the runner reads the tree from the given script. A child called with `@`, `@@`
or `start` instead of `@¬step.` is read too, and gets a warning, because it runs untimed. Any script
in the tree also gets a warning, with file and line, for:

- `exit` or `quit`, which ends the session before `[RUN] END`, so the run fails
- `set serveroutput off`, or the shorter `serverout`, `serveroutp` or `serveroutpu`, which hides
  the `[STEP]` lines that follow

The run stops with exit code 6, before connecting, for:

- a step path built from a substitution variable
- a step call with no space after `@¬step.`, such as `@¬step.tree/a.sql`, which SQLcl would read
  as one file name
- a step script that does not exist
- a loop of calls
- a substitution variable that is used but not defined
- a positional parameter, `¬1` to `¬9`, which only the step script may use
- a script that defines `step`, `run_mode` or a name starting `_sr_`, which the runner uses

A script called more than once is read once.

### Outcome and exit codes

A run is FAILURE if SQLcl exits non-zero, if the log has an error line, or if the log has no
`[RUN] END` line for the run. An error line starts with `ORA-`, `PLS-` or `SP2-`, with
`SQL Error: ` before one of those, with `Unknown Command`, or with `Unknown connection`. SQLcl
prints `Unknown Command` for a line it cannot parse, such as a stray PL/SQL declaration, and carries
on, because `whenever sqlerror` does not apply to it. A missing `[RUN] END` line catches a
session that ended early without an error, such as SQLcl's `Substitution cancelled`. The runner
never exits with `sql.sqlcode`: an exit code keeps only its low 8 bits, so an error number
divisible by 256 (ORA-01536) would exit 0.

On FAILURE the console shows:

```text
[ERROR] FAILURE
[ERROR] failed step: deploy/create/70_package_bodies/item_api.sql
[ERROR] first error: ORA-00942: table or view does not exist
[ERROR] log: logs/dev/runs/20261214_231002_00_full_4242.log
```

`failed step` is the latest step that began and did not end. It is left out of a leaf run.
`first error` shows the ORA- text without SQLcl's `SQL Error: `, and for `Unknown Command` it adds
the command SQLcl could not parse.

| Code | Meaning |
|---|---|
| 0 | SUCCESS |
| 1 | FAILURE during the run |
| 2 | Bad arguments or configuration |
| 6 | A script tree that cannot be run, such as an undefined substitution variable |

Codes 2 and 6 mean the runner did not connect.

## Script Intent

Put an intent block near the top of SQL scripts:

```sql
-- INTENT:
-- Purpose: Add customer preference storage.
-- Approach: Create CUSTOMER_PREFS rather than extending CUSTOMER.
-- Reason: Preferences evolve independently.
-- Expected objects:
--   CUSTOMER_PREFS
--   CUSTOMER_PREFS_PK
-- Risk: Low
-- Prior history checked: None found.
-- END INTENT
```

The block is copied into the run log and SQLite history record.

## Logs

Every run writes a structured log:

```text
logs/<env>/runs/<run_id>.log
```

The log contains:

- `[INFO]`: run id, environment, connection, script path, script hash, run mode, number of scripts in the tree, git commit, dirty-worktree flag, timestamp
- `[INTENT]`: extracted intent block
- `[ACTION]`: SQLcl output, including the `[STEP]` lines and a final `[RUN] END` line
- `[OUTCOME]`: success/failure and SQLcl exit code

Do not commit `logs/`.

## History Commands

Initialize or rebuild the SQLite index:

```bash
bin/db-history-init.sh --schema-only
bin/db-history-init.sh --rebuild
```

Query recent runs:

```bash
bin/db-history-recent.sh [env] [limit]
```

Find failures:

```bash
bin/db-history-failures.sh [term]
```

Search by description using FTS5 when available:

```bash
bin/db-history-similar.sh "package compile failure"
```

Search by script, path, intent, or summary:

```bash
bin/db-history-script.sh package_name [limit]
```

Search by git commit prefix:

```bash
bin/db-history-commit.sh abc1234 [limit]
```

Show a full run record:

```bash
bin/db-history-show.sh <run_id-or-prefix>
```

List the steps of a run, in the order they began, with depth, status, start time and elapsed
seconds:

```bash
bin/db-history-steps.sh <run_id-or-prefix>
```

The `steps` table holds one row for each `[STEP] BEGIN` line in a run's log that carries the run's
`run=` field, keyed by `run_id` and `seq`. It is filled when the runner records a run and when `--rebuild` reads the logs. A step with an
END line is `ok`. A step with no END line did not finish and is `failed`, together with the steps
that enclose it. `new_invalid` is empty when the compile check was skipped. The intent columns
(`purpose`, `runs_on`, `changes_objects`, `destructive`, `expected_objects`) stay empty until a later
phase. Logs from before tree runs have no `[STEP]` lines and give no steps rows. The table is
created with the rest of the schema. To fill it for runs recorded before it existed, run
`bin/db-history-init.sh --rebuild`.

## Passwords

`road-secrets` generates, stores and applies passwords for ROAD development and test environments. Nobody needs to choose or remember one. It also stores API keys for outside services. It keeps each password in the macOS login keychain and keeps the copies up to date: the database user's SQLcl saved connections, or a road-kit app's `config/local.env`. It refuses anything for production. The full design is in `spec/road-secrets-spec-v1.md`.

It is a per-user tool for macOS, installed once per Mac. It is not copied into projects.

```bash
bin/install-road-secrets.sh
```

This builds the Swift package in `tools/road-secrets`, installs the binary at `~/.local/bin/road-secrets` and checks the login keychain. The build records its commit and time, so `road-secrets --version` shows which build is installed, for example `road-secrets 1.9.0 (d5cb8ee, built 2026-11-28T23:20Z)`. `make road-secrets-release` makes the same build without installing it. A plain `swift build` reports `(unknown commit, dev build)`. It needs Swift (`xcode-select --install`) and a road-atlas checkout at `~/Projects/road-atlas`, or wherever `ROAD_ATLAS` points.

Every rebuild gives the binary a new identity. Afterwards, the first read of each Keychain item shows an "Always Allow" prompt on the Mac's screen. Click it once per item, and do not rebuild just before leaving an unattended run.

Keys look like `road/<app>/<env>/<db|principal>/<NAME>`:

```text
road/road-kit/dev/principal/ADMIN    a road-kit scaffold login
road/roadkitdb/dev/db/ADMIN          ADMIN of a database that serves no production
road/livehub/dev/db/LIVEHUB_DEPLOY   a database user, with every saved connection that logs in as it
road/shared/dev/apikey/OPENAI        an API key that no single app owns
```

Every everyday command takes one argument: the key, exactly as `list` prints it. The commands work from any folder.

| Command | What it does |
|---|---|
| `road-secrets list [prefix] [--all]` | Lists keys. Never shows passwords. |
| `road-secrets add --app <app> --env <env> --kind <db\|principal\|apikey> --name <NAME> [details]` | Creates a new entry and sets its first password, or stores an API key |
| `road-secrets set <key>` | Generates a new password and applies it everywhere |
| `road-secrets sync <key>` | Pushes the Keychain password into every copy |
| `road-secrets get <key>` | Prints the password, for scripts |
| `road-secrets copy <key>` | Puts the password on the clipboard, marked concealed so clipboard managers do not keep it |
| `road-secrets check <key>` | Proves the stored password works |
| `road-secrets delete <key> [--yes]` | Removes the entry. Changes nothing else. |
| `road-secrets --version` | Shows the version, the commit it was built from and when |

`add` never asks a question, and it prints the new key when it succeeds. `--kind` is required.

To add a database user, give one saved connection that logs in as it, the wallet and the TNS name. Then do one of these:

- Give the user's current password on standard input. At a terminal, you are prompted and your typing is hidden. If you pipe it in, nothing is printed.
- Use `--via-admin`, once the database's ADMIN entry exists.

```bash
pbpaste | road-secrets add --app roadkitdb --env dev --kind db --name ADMIN \
  --connection roadkit_admin --wallet ~/wallets/roadkitdb.zip --tns roadkitdb_medium
```

```bash
road-secrets add --app livehub --env dev --kind db --name LIVEHUB_DEPLOY --via-admin --yes \
  --connection livehub_av_acc --wallet ~/wallets/roadkitdb.zip --tns roadkitdb_medium
```

The password changes once, and every saved connection that logs in as that user is re-saved, proxy logins included. When there is more than one, pass `--yes`. Later, `road-secrets set <key>` rotates it, with everything else taken from the entry. `set` asks before re-saving several connections when you are at a terminal. Otherwise it needs `--yes`. Run it in a desktop session on the Mac, not over SSH.

To add a road-kit principal, use `road-secrets add --app road-kit --env dev --kind principal --name ADMIN`. The app's folder is `$ROAD_PROJECTS/<app>`, or `~/Projects/<app>` if `ROAD_PROJECTS` is unset. Pass `--project <path>` if it is elsewhere. The folder is stored, so later commands find it from anywhere.

### API keys

To store an API key, pipe it in, or run the command at a terminal and paste it at the hidden prompt. The value is never an argument, nothing is echoed, and one trailing newline is removed. `--note` is optional and is stored beside the key, never in it.

```bash
pbpaste | road-secrets add --app shared --env dev --kind apikey --name OPENAI --note "OpenAI, project road-dev"
```

To replace a key after the service has issued a new one, use `pbpaste | road-secrets set road/shared/dev/apikey/OPENAI`. The tool never generates or rotates API keys itself, and `check` and `sync` have nothing to do for them. `get`, `copy`, `list` and `delete` work as for passwords.

API keys may be live production keys, and `--env prod` is allowed for them. Unlike passwords, they are not limited to dev and test. Any program running as you can read them, and so can Claude Code, unattended and with no approval prompt. Give every stored key only the permissions it needs, and set a spending cap wherever the service offers one.

`list` prints one line per entry, `key<TAB>date<TAB>label`, for every kind. ClipGrid's password panel reads that output, so its format is kept stable.

`set`, `sync` and `check` on a key that does not exist exit 3 and show the `add` command to use. `add` on a key that exists exits 2 and points to `set`.

### Approval gate for ADMIN work

Add these rules to the `ask` list in `~/.claude/settings.json`. That file applies to every project, and the Code tab of the Claude desktop app reads it too. Claude Code then asks before running a script as ADMIN, or before reading an ADMIN password.

```json
{
  "permissions": {
    "ask": [
      "Bash(bin/run-sql.sh --env admin *)",
      "Bash(./bin/run-sql.sh --env admin *)",
      "Bash(road-secrets get *ADMIN)",
      "Bash(road-secrets copy *ADMIN)",
      "Bash(*/road-secrets get *ADMIN)",
      "Bash(*/road-secrets copy *ADMIN)"
    ]
  }
}
```

These rules are a prompt, not a security boundary. The same program can be called in forms they do not match.

## Testing

Offline tests do not require Oracle Database:

```bash
make test
```

This runs shell syntax checks, ShellCheck when installed, SQLite schema creation, fixture log rebuild, and basic runner validation paths.

road-secrets unit tests, which need Swift but no database or Keychain:

```bash
make road-secrets-test
```

Live smoke test:

```bash
bin/run-sql.sh --env dev --script examples/verify-connection.sql --log-level debug
```

## Repository Hygiene

Ignored local/runtime files:

- `.codex/`
- `logs/`
- `config/connections.conf`
- `.DS_Store`

Before publishing, confirm no generated logs, wallets, credentials, or local connection maps are staged.
