---
name: sql-runner
description: Use when installing, updating, configuring, or operating the sql-runner framework for Oracle SQLcl execution, including safe SQL script runs, drivers and the bin/sql files, run logs, db-history queries, and production guardrails.
---

# sql-runner

Use this skill for Oracle Database project work that should run SQL through the `sql-runner` framework.

## Core Rule

Connect to a database only through `bin/run-sql.sh`: a normal run for a script that changes the database, and `bin/run-sql.sh --query` for anything that reads a value or runs a short statement, including ad-hoc reads. Do not call `sql -name`, `sql user/password@...` or `connect` directly. The exceptions are saving a wallet or writing the connection map with `sql /nolog`, and ADMIN scripts that create schemas. Do not run another project's SQL with the central `sql-runner` checkout. Install or update `sql-runner` into the target project, change to that project root, then use the project-local runner:

```bash
cd <project-root>
bin/run-sql.sh --env <env> --script <file.sql>
```

## Install Or Update

If the current project does not have `bin/run-sql.sh`, offer to install it from the source repo:

```bash
skills/sql-runner/scripts/install-sql-runner.sh --target <project-root>
```

If this skill is installed globally without the full repository checkout, the installer fetches from:

```text
git@github.com:simongriffiths/sql-runner.git
```

After install, ask the user to configure `config/connections.conf` unless it already exists. Do not commit `config/connections.conf`.

## Required Workflow For SQL Work

1. Confirm you are in the target project root, not the central `sql-runner` source repository.
2. Confirm `bin/run-sql.sh` exists at the project root.
3. Confirm `config/connections.conf` exists, or identify the intended `SQL_RUNNER_CONFIG`.
4. Before changing or running SQL, search prior history when a history DB exists:
   - `bin/db-history-similar.sh "<task description>"`
   - `bin/db-history-script.sh <object-or-script-term>`
   - `bin/db-history-failures.sh <term>`
5. For more than one script, write a driver that brackets each call with `@bin/sql/log BEGIN <file>` and `@bin/sql/log END <file>`, and run the driver once.
6. Run SQL only through the target project's `bin/run-sql.sh --env <env> --script <file.sql>`.
7. For production, require explicit user confirmation and `ALLOW_PROD_SQL=yes`. A saved connection listed under an environment named `prod` or `prod_<anything>` is production, and so is every connection in a map that holds `protected=yes`.
8. After execution, review:
   - console status
   - log file path
   - any `[WARN] INVALID BEFORE RUN` lines: objects that were invalid before the script ran
   - any `[ERROR] INVALID` lines: the runner fails a run that leaves an invalid object, and marks one that was already invalid before the run
   - SQLite history record when available
9. Do not repeat a previously failed approach unless the new attempt explains why it differs.

## Passwords

These rules apply where `road-secrets` is installed. It is an optional tool for macOS, kept in the sql-runner repository.

When a script or test needs a password or an API key, get it with `road-secrets get <key>`. Pass it on through standard input or an environment variable. Entries may hold live passwords and live API keys. Read them only when the task needs them, and never print them.

- Never echo a password.
- Never write one to a file in a repository.
- Never ask the user for one.
- Always call the tool as `road-secrets`, never by its full path.
- Always write keys exactly as `road-secrets list` prints them, such as `db/mydb/DEPLOY_USER`, `app/mydb/my-app/ADMIN` or `apikey/shared/OPENAI`. `set`, `sync`, `get`, `copy`, `check` and `delete` take only the key.
- Create a new entry with `add`, never by guessing a key for `set`. Do not guess `--kind`. Use the form for the kind:
  - `road-secrets add --kind db --db <database> --name <USER> --connection <name> --wallet <zip|dir> --tns <name>`
  - `road-secrets add --kind app --db <database> --app <app> --name <USER> --env <env>`
  - `road-secrets add --kind apikey --owner <app|shared> --name <NAME>`
- Pass a current password or an API key only through standard input, never as an argument. If you do not have the current password, use `--via-admin` or ask the user to run `add` themselves.
- Run `set` on an entry for a live database or app only when the user has asked for it in this session. It changes a live password, and for an app user it ends every live session.
- A key that starts `road/` has a version 1 name. Only `list`, `get`, `copy` and `rename` accept it. Ask the user before renaming one.
- Always write `--env` as the first argument to `bin/run-sql.sh`. The user's approval rules for ADMIN work depend on it.

If `road-secrets` is not installed, use the project's own way of handling passwords. You can tell the user about `bin/install-road-secrets.sh` in the sql-runner repository. Do not install it into a project.

## Drivers and bin/sql files

The runner starts `sql /nolog`, runs `@bin/sql/session` and `@bin/sql/connect <saved connection>`, then `@bin/sql/compile_schema` and `@bin/sql/check_invalid WARN`, then the script, then `@bin/sql/compile_schema` and `@bin/sql/check_invalid FAIL`. `WARN` reports invalid objects without failing the run, so a script can fix them. Scripts can include any file in `bin/sql/` with `@`: `log`, `connect`, `check_object`, `check_target` and `check_empty`.

Every connect, the runner's first one and any in a driver, goes through `@bin/sql/connect <saved connection>`. It runs `bin/sql/guard.sh` first. The guard refuses a connection that is not in the connection map, and a protected one without `ALLOW_PROD_SQL=yes`. A refusal prints `[ERROR] GUARD REFUSED` and ends the session. A failed connect prints `[ERROR] CONNECT FAILED` and ends the session too. If the map holds `expect_db=<name>`, `connect` raises ORA-20992 unless the database name is that name, or ends with `_` and that name, ignoring case. For example, `expect_db=ADBDEMO02` matches `G04882E973A17CF_ADBDEMO02` but `expect_db=ADBDEMO` does not. Never connect with a bare `connect` command, which skips the guard.

## Query mode

To read a value into a shell script, or to run a short statement whose SQL holds a secret, use `bin/run-sql.sh --query --env <env>` with the SQL on standard input or in `--script <file>`. It goes through the same guard and `expect_db` check as a normal run. The caller's output goes to standard output unchanged; the connect lines go to standard error. It writes no log and no run history. Arguments after `--` reach the SQL as `&1`, `&2` and so on; never pass a secret as an argument, because `ps` shows it. An error line in the output fails the command. With `--allow-errors` the SQL carries on after an error and the command exits 0, but a failed connect or `expect_db` check still fails. Query mode is experimental.

A driver looks like this:

```sql
@bin/sql/log BEGIN deploy/create/10_tables/items.sql
@deploy/create/10_tables/items.sql
@bin/sql/log END deploy/create/10_tables/items.sql
```

Sessions start with `serveroutput off`. A script that prints with `dbms_output` turns it on itself. See `spec/run-sql-v2-minimal.md` in the sql-runner repository.

## Commands

- Run SQL: `bin/run-sql.sh --env dev --script path/to/script.sql`
- Debug SQLcl output: `bin/run-sql.sh --env dev --script path/to/script.sql --log-level debug`
- Read a value: `value=$(bin/run-sql.sh --query --env dev --script path/to/query.sql -- <args>)`
- Rebuild history: `bin/db-history-init.sh --rebuild`
- Recent runs: `bin/db-history-recent.sh [env] [limit]`
- Failures: `bin/db-history-failures.sh [term]`
- Similar history: `bin/db-history-similar.sh "<description>"`
- Script/object history: `bin/db-history-script.sh <term> [limit]`
- Commit history: `bin/db-history-commit.sh <commit-prefix> [limit]`
- Show run: `bin/db-history-show.sh <run_id-or-prefix>`

## References

Read `references/workflow.md` when you need more detail on installation, production safety, or post-run review.
