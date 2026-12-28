# sql-runner

Small, auditable SQLcl runner for Oracle Database projects.

`sql-runner` runs project SQL scripts through saved SQLcl connections, writes structured logs under `logs/<env>/runs`, and indexes run history into SQLite when `sqlite3` is available.

The log files are the source of truth. The SQLite database is only a rebuildable query surface.

`spec/run-sql-spec.md` is the full specification of the runner.

## Requirements

- Bash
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

The map is also the list of saved connections a repository may use. Two settings lines may go in it:

```text
expect_db=ADBDEMO02
protected=yes
```

- `expect_db` names the database. After each connect, the runner checks that the database name
  is that name, or ends with `_` and that name, ignoring case. Autonomous Database names start with
  a tenancy prefix, so `expect_db=ADBDEMO02` matches `G04882E973A17CF_ADBDEMO02`, and
  `expect_db=ADBDEMO` does not. A map without it gets a `[WARN]` line and no check.
- `protected=yes` protects every connection in the map, as if each were production.

A map lists the connections of one database. A repository with two databases keeps a map for each.

## Running SQL

```bash
bin/run-sql.sh --env <name> --script <file.sql> [--log-level normal|debug]
```

Production execution is guarded:

```bash
ALLOW_PROD_SQL=yes bin/run-sql.sh --env prod --script deploy/create/00_full.sql
```

A saved connection is protected if any environment that maps to it is named `prod` or starts with
`prod_`, or if the map holds `protected=yes`. A protected connection needs `ALLOW_PROD_SQL=yes`.
The runner checks this with `bin/sql/guard.sh` before it starts SQLcl, and `connect` checks it again.

### Connection guard

Every connect goes through `@bin/sql/connect`: the runner's first connect, and any connect a driver
makes inside the session. Before it connects, `connect` runs `bin/sql/guard.sh`, which reads the
same map as the runner. The guard refuses a saved connection that is not on the right-hand side
of a map line. It also refuses a protected connection unless `ALLOW_PROD_SQL=yes` is set. A refusal
prints `[ERROR] GUARD REFUSED <connection>: <reason>` and ends the session before the connect.

`connect` then disconnects before it connects. If the connect fails, `connect` prints
`[ERROR] CONNECT FAILED` and ends the session, so no later statement runs. SQLcl itself would carry
on after a failed connect, so `connect` checks for a session and runs `bin/sql/abort` when there is
none, or `bin/sql/connected` when there is one.

The guard writes its result to `tmp/guard_<run id>.sql`, and the runner removes it at the end of the
run. Run alone in SQLcl, the guard reads `config/connections.conf` and writes `tmp/guard_.sql`.
Keep `tmp/` out of git.

The runner starts `sql /nolog` in the project root and sends one session:

```sql
@bin/sql/session
@bin/sql/connect <saved connection>
@bin/sql/compile_schema
@bin/sql/check_invalid WARN
@<script>
@bin/sql/compile_schema
@bin/sql/check_invalid FAIL
exit success
```

Before the script, the runner recompiles the schema and prints `[WARN] INVALID BEFORE RUN` for each
object that is still invalid. This does not fail the run, so a script can fix the object.
After the script, an object left invalid fails the run, and every later run in that schema until it
is fixed. An object that was already invalid before the run is marked
`(already invalid before the run)` on its `[ERROR] INVALID` line.

A run is FAILURE if SQLcl exits non-zero, or the log has a line starting `ORA-`, `PLS-`, `SP2-`,
`SQL Error: ORA-`, `SQL Error: PLS-`, `SQL Error: SP2-`, `Unknown connection`, `Unknown Command`,
`[ERROR] GUARD REFUSED` or `[ERROR] CONNECT FAILED`.
The runner never exits with `sql.sqlcode`: an exit code keeps only its low 8 bits, so an error number
divisible by 256 (ORA-01536) would exit 0. On failure the console shows the failed step (the last
`BEGIN` with no `END`), the first error line and the log path.

## Query mode

`bin/run-sql.sh --query` runs SQL and prints its output for the caller, through the same connection
guard and `expect_db` check as a normal run. Use it in place of a direct `sql -S -name <connection>`
call when a shell script needs a value, or when the SQL holds a secret that must not be logged.

```bash
token=$(bin/run-sql.sh --query --env dev <<'SQL'
set heading off feedback off pagesize 0
select road_auth_api.mint_token('alice') from dual;
SQL
)
```

```bash
bin/run-sql.sh --query (--env <name> | --connection <saved connection>) [--script <file.sql>] [--allow-errors] [-- <args>]
```

- `--connection` names a saved connection directly. It must still be in the map.
- The SQL comes from standard input, or from `--script <file>`.
- Arguments after `--` reach the SQL as `&1`, `&2` and so on. For a script they are passed as
  `@<file> <args>`; for standard input they are set with `define 1 = "<arg>"` lines before the SQL.
  An argument cannot hold a double quote or a new line. Anyone on the machine can see arguments with
  `ps`, so never pass a secret as an argument. Put it in the SQL on standard input.
- `--allow-errors` is for callers that check the output themselves. After the connect it sets
  `whenever sqlerror continue none`, so the SQL carries on after an error, and the command exits 0
  even when the output has an error line. A failed connect or `expect_db` check still fails.

The guard runs in the shell first; a refusal prints `[ERROR] GUARD REFUSED` on standard error and
exits with code 2 before SQLcl starts. The session runs `@bin/sql/connect`, then
`set define on verify off timing off`, then a marker line, then the SQL. Lines before the marker,
from `connect`, go to standard error. Lines after it go to standard output unchanged, so the SQL's
own `set` commands decide the format. A line that matches the failure rule of a normal run fails the
command and prints `[ERROR] first error: <line>` on standard error, even when it is data. If the
marker never appears, the connect or the database check failed, and the command fails.

Query mode writes no log, no run history and no temporary file holding the SQL, its arguments or
its output. The only file is the guard's `tmp/guard_query_<pid>.sql`, which holds the connection name
and the expected database and is removed when the command ends. There is no `session`,
`compile_schema` or `check_invalid`: query mode is for queries and short statements, not build steps.

The code is in `bin/sql/query.sh`. It refuses to run unless `bin/run-sql.sh --query` started it.

## SQL files in `bin/sql/`

Each file runs on its own (`sql -name <saved connection> @bin/sql/<file> <args>`) and can be included
from any script with `@bin/sql/<file>`.

| File | What it does |
|---|---|
| `session` | `whenever` settings, `feedback on`, `timing on`, `serveroutput off`, `define off`, `sqlblanklines on`; declares the bind variable `invalid_before` |
| `connect <saved connection>` | Runs the connection guard, disconnects, connects, checks `expect_db` (ORA-20992), disables parallel DML, prints `[INFO] CONNECTED <user>@<database>` |
| `abort`, `connected` | Run by `connect` after the connect: `abort` prints `[ERROR] CONNECT FAILED` and exits with failure; `connected` does nothing |
| `log BEGIN\|END <name>` | Prints `<date time> BEGIN <name>`; no database call |
| `compile_schema` | Recompiles invalid objects, if there are any |
| `check_invalid WARN\|FAIL` | Lists invalid objects with their errors. `WARN` prints `[WARN] INVALID BEFORE RUN` lines and saves the names. `FAIL` prints `[ERROR] INVALID` lines, marks the saved names, and raises ORA-20990. With no argument, or any argument other than `WARN`, it runs as `FAIL`. Needs `session` first, which declares `invalid_before` |
| `check_object <TYPE> <NAME>` | Raises ORA-20991 if the object is missing or invalid; quote `"PACKAGE BODY"` |
| `check_target <USER> [<DATABASE>]` | Raises ORA-20992 if the session is on another user, or the database name is not `<DATABASE>` and does not end with `_<DATABASE>` (case ignored) |
| `check_empty` | Raises ORA-20993 if the schema holds any object |

`guard.sh <saved connection>` is a shell script beside them. `connect` runs it before connecting.
`query.sh` runs query mode. Both must stay executable.

`make db-test` tests these files in the saved connection `sql_runner_dev`.

## Logs

Every run writes a structured log:

```text
logs/<env>/runs/<run_id>.log
```

The log contains:

- `[INFO]`: run id, environment, connection, script path, script hash, git commit, dirty-worktree flag, timestamp
- `[ACTION]`: SQLcl output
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

Search by script, path, intent, or summary (intent is empty for new runs):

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

## Passwords

`road-secrets` generates, stores and applies passwords for Oracle database users and road-kit app users. It also stores API keys for outside services. It keeps each password in the macOS login keychain and keeps the copies up to date: the database user's SQLcl saved connections, or the app's `config/local.env`. Live and development passwords are handled the same way. Anything stored here can be read by Claude Code, so keep a password that Claude must not see somewhere else. The full design is in `spec/road-secrets-spec.md`.

It is a per-user tool for macOS, installed once per Mac. It is not copied into projects.

```bash
bin/install-road-secrets.sh
```

This builds the Swift package in `tools/road-secrets`, installs the binary at `~/.local/bin/road-secrets` and checks the login keychain. The build records its commit and time, so `road-secrets --version` shows which build is installed, for example `road-secrets 2.0.0 (d5cb8ee, built 2026-12-18T10:20Z)`. `make road-secrets-release` makes the same build without installing it. A plain `swift build` reports `(unknown commit, dev build)`. It needs Swift (`xcode-select --install`) and a road-atlas checkout at `~/Projects/road-atlas`, or wherever `ROAD_ATLAS` points.

Every rebuild gives the binary a new identity. Afterwards, the first read of each Keychain item shows an "Always Allow" prompt on the Mac's screen. Click it once per item, and do not rebuild just before leaving an unattended run.

A key names what the credential is for. `list` prints each key with a label:

```text
db/roadkitdb/ROAD_DEPLOY        ROAD_DEPLOY on roadkitdb          a database user, with every saved connection that logs in as it
db/roadkitdb/ADMIN              ADMIN on roadkitdb                the database's ADMIN; each database has one
app/roadkitdb/road-kit/ADMIN    ADMIN for road-kit on roadkitdb   a road-kit app user
apikey/shared/OPENAI            OPENAI API key for shared         an API key that no single app owns
```

Database, app and owner names are lowercase. User names and API key names are uppercase, and lowercase is rejected rather than converted.

Every everyday command takes one argument: the key, exactly as `list` prints it. The commands work from any folder.

| Command | What it does |
|---|---|
| `road-secrets list [prefix] [--all]` | Lists keys and labels. Never shows passwords. |
| `road-secrets add --kind <db\|app\|apikey> [parts] [details]` | Creates a new entry and sets its first password, or stores an API key |
| `road-secrets set <key>` | Generates a new password and applies it everywhere |
| `road-secrets sync <key>` | Pushes the Keychain password into every copy |
| `road-secrets get <key>` | Prints the password, for scripts |
| `road-secrets copy <key>` | Puts the password on the clipboard, marked concealed so clipboard managers do not keep it |
| `road-secrets check <key>` | Proves the stored password works |
| `road-secrets generate` | Prints a new password. Stores nothing and changes nothing. |
| `road-secrets delete <key> [--yes]` | Removes the entry. Changes nothing else. |
| `road-secrets rename <old-key> <new-key>` | Gives an entry a new key, keeping its password. Changes nothing else. |
| `road-secrets --version` | Shows the version, the commit it was built from and when |

`add` never asks a question, and it prints the new key when it succeeds. `--kind` is required.

To add a database user, give `--db` and `--name`, one saved connection that logs in as the user, the wallet and the TNS name. The database named by the TNS name must be `--db`. Then do one of these:

- Give the user's current password on standard input. At a terminal, you are prompted and your typing is hidden. If you pipe it in, nothing is printed.
- Use `--via-admin`, once the database's ADMIN entry exists.

```bash
pbpaste | road-secrets add --kind db --db roadkitdb --name ADMIN \
  --connection roadkit_admin --wallet ~/wallets/roadkitdb.zip --tns roadkitdb_medium
```

```bash
road-secrets add --kind db --db roadkitdb --name ROAD_DEPLOY --via-admin --yes \
  --connection road_kit_rk --wallet ~/wallets/roadkitdb.zip --tns roadkitdb_medium
```

The password changes once, and every saved connection that logs in as that user is re-saved, proxy logins included. When there is more than one, pass `--yes`. Later, `road-secrets set <key>` rotates it, with everything else taken from the entry. `set` asks before re-saving several connections when you are at a terminal. Otherwise it needs `--yes`. Run it in a desktop session on the Mac, not over SSH.

To add an app user, use `road-secrets add --kind app --db roadkitdb --app road-kit --name ADMIN --env dev`. `--env` is the environment name the app's `bin/set-principal-password.sh` takes, such as `dev` or `prod`. It is stored with the entry, not in the key. The ORDS URL comes from the database's `host` line in road-atlas, unless you give `--ords-url`. The app's folder is `$ROAD_PROJECTS/<app>`, or `~/Projects/<app>` if `ROAD_PROJECTS` is unset. Pass `--project <path>` if it is elsewhere. The folder is stored, so later commands find it from anywhere. Changing an app user's password ends every live session for that user, including real users of a live app.

### API keys

To store an API key, pipe it in, or run the command at a terminal and paste it at the hidden prompt. The value is never an argument, nothing is echoed, and one trailing newline is removed. `--owner` is the app that uses the key, or `shared`. `--note` is optional and is stored beside the key, never in it.

```bash
pbpaste | road-secrets add --kind apikey --owner shared --name OPENAI --note "OpenAI, project road-dev"
```

To replace a key after the service has issued a new one, use `pbpaste | road-secrets set apikey/shared/OPENAI`. The tool never generates or rotates API keys itself, and `check` and `sync` have nothing to do for them. `get`, `copy`, `list` and `delete` work as for passwords.

Any program running as you can read the stored keys, and so can Claude Code, unattended and with no approval prompt. Give every stored key only the permissions it needs, and set a spending cap wherever the service offers one.

### Entries with version 1 names

Entries made before version 2.0 have keys such as `road/road-kit/dev/principal/ADMIN`. `list` still shows them, labelled "(old name: rename it)", and `get` and `copy` still work on them. Every other command refuses them. Give each one a version 2 name with `rename`, for example:

```bash
road-secrets rename road/roadkitdb/dev/db/ROAD_DEPLOY db/roadkitdb/ROAD_DEPLOY
road-secrets rename road/road-kit/dev/principal/ADMIN app/roadkitdb/road-kit/ADMIN
```

`rename` keeps the password, and moves an old `principal` entry's environment into the entry. For an app user, it sets the ORDS URL from road-atlas for the new key's database, or from `--ords-url`, and prints the old and new URLs if they differ.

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
