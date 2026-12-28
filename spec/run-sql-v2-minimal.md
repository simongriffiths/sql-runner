# run-sql v2: minimal specification

> The full current specification is `run-sql-spec.md`. This document records the design of version 2, the
> reasons for it, and the conventions for scripts in Section 4.

**Version:** 0.6 (draft)
**Date:** 2026-12-17
**Status:** Version 0.3 approved on 16 December 2026 and built in `bin/run-sql.sh` and `bin/sql/` (`b5f6644`). It replaces `run-sql-v2-spec-v1.md`. Version 0.4 adds the connection guard (Section 3.6). It was built on 16 December 2026 and tagged `v2.0.0`. `v2.0.1` makes the database match exact (Section 3.6.3) and stops the installer replacing a repository's own example files. Version 0.5 adds the invalid-object check before the run (Section 3.2). It was built on 17 December 2026 and tagged `v2.0.2`. Version 0.6 adds query mode (Section 3.7) and the rule against connecting directly (Section 3.8). It was built on 17 December 2026 and tagged `v2.1.0`. Open questions are in Section 8.

## 1. Purpose

`bin/run-sql.sh` runs one SQL script in one SQLcl session, through SQLcl saved connections, copies
everything SQLcl prints into a log, and records SUCCESS or FAILURE correctly.

Each thing the runner does inside the database is a small SQL file in `bin/sql/`: session
settings, connecting, logging a step, recompiling, and checks. Each file can be run and tested on
its own, and any script can include it with `@`. A file may hold SQLcl commands, host commands,
SQL or PL/SQL. Because everything runs inside SQLcl, a whole build runs in a single session, and
a script can move to another saved connection within that session.

The shell script keeps only what must happen outside SQLcl: choosing the saved connection,
starting SQLcl, writing the log, and deciding the outcome.

## 2. Files in `bin/sql/`

Every file can be run on its own, for example
`sql -name sql_runner_dev @bin/sql/check_empty.sql`, and included from any script as
`@bin/sql/<file>`, because the runner starts SQLcl in the project root. Files that take
parameters switch `set define on` around the lines that use `&1`, and switch it off again, so
`&` stays literal in the scripts they are called from.

| File | Called as | What it does |
|---|---|---|
| `session.sql` | `@bin/sql/session` | Sets `whenever oserror` and `whenever sqlerror exit failure rollback`, `feedback on`, `timing on`, `serveroutput off`, `define off`, `sqlblanklines on`. Declares the bind variable `invalid_before`, `varchar2(4000)`. |
| `connect.sql` | `@bin/sql/connect <saved connection>` | Runs the connection guard (Section 3.6), disconnects, runs `connect -name <saved connection>`, checks the database reached (Section 3.6), then runs `alter session disable parallel dml` and prints `[INFO] CONNECTED <user>@<database>`. |
| `log.sql` | `@bin/sql/log BEGIN <name>` | Prints `<date and time> BEGIN <name>` (or `END`) with a host `echo`. It makes no database call. |
| `compile_schema.sql` | `@bin/sql/compile_schema` | If any object in `USER_OBJECTS` is invalid, runs `dbms_utility.compile_schema(user, compile_all => false)`. Otherwise does nothing. |
| `check_invalid.sql` | `@bin/sql/check_invalid WARN` or `FAIL` | Prints each invalid object with its `USER_ERRORS` rows. `WARN` prints `[WARN] INVALID BEFORE RUN <type> <name>`, saves the names in `:invalid_before` and does not fail. No argument, or any argument other than `WARN`, means `FAIL`, so scripts written for 0.4 keep working. `FAIL` prints `[ERROR] INVALID <type> <name>`, adds `(already invalid before the run)` for a name saved by `WARN`, and raises `ORA-20990` if any object is invalid. |
| `check_object.sql` | `@bin/sql/check_object <TYPE> <NAME>` | Raises `ORA-20991` if the object does not exist or is invalid. `TYPE` with a space, such as `PACKAGE BODY`, is quoted. |
| `check_target.sql` | `@bin/sql/check_target <USER> [<DATABASE>]` | Raises `ORA-20992` if the session's user is not the one given, or the database name does not match the one given (Section 3.6.3). |
| `check_empty.sql` | `@bin/sql/check_empty` | Raises `ORA-20993` if the schema holds any object. Used before a build from empty. |

| `abort.sql`, `connected.sql` | from `connect.sql` | `abort.sql` prints `[ERROR] CONNECT FAILED` and runs `exit failure`. `connected.sql` does nothing (Section 3.6.2). |
| `query.sh` | `bin/run-sql.sh --query ...` only | Runs query mode (Section 3.7). Refuses to run unless `run-sql.sh` started it. |
| `guard.sh` | `host bin/sql/guard.sh <saved connection>`, from `connect.sql` | Decides whether the connection may be used (Section 3.6.1). It writes a one-line SQL file that `connect.sql` then runs. |

Each SQL file is under 20 lines, except `connect.sql` at 22 and `check_invalid.sql` at 39. `check_invalid.sql` needs `@bin/sql/session` first, because the session declares `:invalid_before`; run alone it prints SP2-0552. `guard.sh` is a 39-line shell script because the guard must run before any database is connected.

### 2.1 Why these settings

- `serveroutput off`: with it on, SQLcl 26.3.2 asks the database for output after every command,
  including each `set`, `prompt` and comment line. Each request is a round trip: about 22 ms on
  quoratedb, and 150 to 500 ms on a far database. A script that prints with `dbms_output` turns
  serveroutput on itself.
- `alter session disable parallel dml`: parallel DML caused ORA-12801 and ORA-12860 in the run
  history. It is in `connect.sql` because it applies to one database session, and a script that
  connects again needs it again.
- `define off`: JSON, URLs and data strings contain `&`. Configuration uses bind variables
  (Section 4.3).

## 3. `bin/run-sql.sh`

### 3.1 Arguments and connection

`bin/run-sql.sh --env <env> --script <file.sql>` maps `<env>` to a saved connection through
`config/connections.conf`, as today. Production still needs `ALLOW_PROD_SQL=yes`.

### 3.2 The session

The runner starts `sql /nolog` in the project root and sends:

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

The two lines before the script recompile the schema and report any object that is still invalid.
An invalid object can be the reason a script fails, so the log shows it before the script's own
output. The report does not fail the run, so a script that fixes an invalid object can run and
succeed.

The two lines after the script fail the run if any object is invalid, including one that was
invalid before the run. The failure lines mark those objects `(already invalid before the run)`,
so a reader can tell an object this run broke from one that was already broken.

`:invalid_before` holds about 100 names. Past that, some objects lose the mark, and the run still
fails. A driver that connects to another schema compares against the first schema's names, which
affects only the mark.

### 3.3 Outcome

A run is FAILURE if SQLcl exits with a code other than 0, or the log has a line that starts with:

- `ORA-`, `PLS-`, `SP2-` or `Unknown connection` (as today);
- `SQL Error: ORA-`, `SQL Error: PLS-` or `SQL Error: SP2-`, which is how SQLcl reports an
  error in a SQL statement;
- `Unknown Command`. SQLcl prints this for a line it cannot parse, does not act on
  `whenever sqlerror`, and carries on, so today such a run is logged as SUCCESS.
- `[ERROR] GUARD REFUSED` or `[ERROR] CONNECT FAILED`, from the connection guard (Section 3.6).

### 3.4 Console on failure

```
[ERROR] FAILURE
[ERROR] failed step: <name from the last BEGIN line that has no END line>
[ERROR] first error: <the first line that matched Section 3.3>
[ERROR] log: <log path relative to the project root>
```

The `failed step` line is left out when the log has no `BEGIN` lines. This covers atlas ledger
entry B-06.

### 3.5 INTENT blocks

The runner stops copying a script's comment INTENT block into the log. The `intent` column of the
run history is empty for new runs.

### 3.6 Connection guard

Every connect goes through `connect.sql`: the runner's own first connect, and any connect a driver
makes inside the session (Section 4.4). The guard therefore covers both. Before version 0.4, a
driver could connect to any saved connection, including a live one, and `ALLOW_PROD_SQL` was
checked only for the runner's own `--env`.

#### 3.6.1 Which connections may be used

`guard.sh` reads the connection map that the runner uses: the file named by `SQL_RUNNER_CONFIG`, or
`config/connections.conf`. SQLcl passes its environment to host commands, so the setting reaches
the guard inside the session.

- The saved connection must appear on the right-hand side of a line in the map. Any other name is
  refused. The map is the list of connections a repository may use.
- A connection is protected if its environment name is `prod` or starts with `prod_`, or if the map
  holds the line `protected=yes`, which protects every connection in it.
- A protected connection is refused unless `ALLOW_PROD_SQL=yes` is set.
- The runner's own check for `--env` uses the same rule. Today it checks only the name `prod`, so
  road-tracker's `prod_tenancy` and `prod_admin` run without the override.

The guard writes `tmp/guard_<run id>.sql`. For an allowed connection it holds `prompt [INFO]
GUARD OK <connection>`. For a refused one it holds `prompt [ERROR] GUARD REFUSED <connection>:
<reason>` and `exit failure`. `connect.sql` runs that file, so a refusal ends the session before the
connect. The run id comes from the runner as `SQL_RUNNER_RUN_ID`, so two runs at once use different
files. Run alone in SQLcl, the guard uses `config/connections.conf` and the file
`tmp/guard_.sql`, because SQLcl expands an unset variable to nothing. The runner replaces any
character outside `A-Z`, `a-z`, `0-9` and `_` in the run id with `_`, so the file name is always safe.

A host command runs in the directory of the script that is running, not in the project root. So
`connect.sql` changes to the project root, which SQLcl holds in `&_PWD`, before it starts the
guard. It also deletes any earlier guard file first. If the guard cannot run, no file exists, the
`@` that follows fails with SP2-0310, and the session ends.

A saved connection listed under both a development name and a protected name is protected under
either. The runner's own `--env` check and the guard use the same rule.

#### 3.6.2 Disconnect first

`connect.sql` runs `disconnect` before `connect -name`. Spike 2 (Section 8) showed why:

- Without `disconnect`, a failed connect leaves the session connected as the earlier user, and the
  next query runs there.
- With `disconnect`, the next query fails with `SP2-0640: Not connected`.
- In both cases SQLcl prints `Unknown connection <name>`, does not act on `whenever sqlerror`, and
  carries on to the end of the script.

So `connect.sql` also ends the session on a failed connect. Before the connect it sets the next file
to `bin/sql/abort`. After the connect it selects `bin/sql/connected` into that setting. If the
session is not connected, the select fails and the setting keeps `bin/sql/abort`, which prints
`[ERROR] CONNECT FAILED` and runs `exit failure`.

#### 3.6.3 Database reached

A map may hold the line `expect_db=<name>`, for example `expect_db=ADBDEMO02`. After each connect,
`connect.sql` checks the database name and raises `ORA-20992` if it does not match. The name
matches if it equals the whole database name, or the part after the last underscore, ignoring case.
Autonomous Database names start with a generated prefix, such as `G04882E973A17CF_ADBDEMO02`, so
`ADBDEMO02` matches that name and `ADBDEMO` does not. Version 2.0.0 accepted any name that the
database name contained, so `ADBDEMO` passed on adbdemo02. Version 2.0.1 corrected this. A map
without `expect_db` gets no check, and the guard prints `[WARN] no expect_db in <map>`.

`expect_db` belongs to the map, because a map lists the connections of one database. A repository
with two databases, such as ai-live-hub, keeps a map for each one.

### 3.7 Query mode

`bin/run-sql.sh --query` runs SQL and returns its output to the caller, with the same connection
guard as a normal run. It replaces direct `sql -S -name <connection>` calls in shell scripts. Those
calls skip the guard and the database check. Callers use them because they need the output as a
value, or because the SQL holds a secret that must not be logged.

```bash
token=$(bin/run-sql.sh --query --env dev <<'SQL'
set heading off feedback off pagesize 0
select road_auth_api.mint_token('alice') from dual;
SQL
)
```

#### 3.7.1 Arguments

- `--env <name>` selects the connection from the map, as a normal run does. `--connection <saved
  connection>` names a saved connection directly. It must still appear in the map.
- The SQL comes from standard input, or from `--script <file>`.
- Any arguments after `--` are passed to the SQL as `&1`, `&2` and so on, as `sql @file args` does.
  Arguments can be seen by any user of the machine with `ps`, so they must never carry a secret.
  Secrets go in the SQL on standard input.
- `--allow-errors` sends `whenever sqlerror continue none` after the connect, so the caller's SQL carries on after an
  error, and returns exit code 0 even when the output holds an error line. It is for callers that
  check the output themselves. A refused connection, a failed connect or a wrong database still
  fails.

#### 3.7.2 One entry point

The code is in `bin/sql/query.sh`. The first lines of `bin/run-sql.sh` hand over to it before
anything else runs, including the run id and the log file:

```bash
if [[ "${1:-}" == "--query" ]]; then
  shift
  SQL_RUNNER_ENTRY=run-sql exec "$(dirname "$0")/sql/query.sh" "$@"
fi
```

`query.sh` refuses to run, with `[ERROR] use bin/run-sql.sh --query` and exit code 2, unless
`SQL_RUNNER_ENTRY` is `run-sql`. This steers people and agents to the documented command. It does
not stop a caller that sets the variable itself, and it does not need to: the guard and the database
check apply however `query.sh` is started.

#### 3.7.3 What it does

1. Runs `bin/sql/guard.sh` in the shell, before SQLcl starts. A refusal prints the guard's
   `[ERROR] GUARD REFUSED` line on standard error and exits with code 2. No session is opened.
2. Starts `sql -S /nolog` and sends, through a pipe:
   - `whenever oserror` and `whenever sqlerror exit failure rollback`;
   - `@bin/sql/connect <saved connection>`, which disconnects, connects, checks `expect_db` with the
     rule in Section 3.6.3, and turns parallel DML off;
   - `set define on verify off timing off`, so `&1` works and the session behaves as the direct
     calls it replaces did. A caller that needs `&` taken literally runs `set define off` itself.
     `verify off` matters: `connect.sql` leaves verify on, which would print each line that uses
     `&1` as `old:` and `new:` lines in the caller's output;
   - one `define 1 = "<argument>"` line for each argument, when the SQL comes from standard input.
     With `--script`, the arguments follow the file name instead. An argument holding a double quote
     or a new line is refused with exit code 2;
   - `prompt` with a marker line;
   - the caller's SQL;
   - `exit`.
3. Passes the output through a small `awk` filter. Lines before the marker go to standard error.
   Lines after it go to standard output unchanged, so the caller's own `set` commands decide the
   format. The filter notes the first line that matches the failure rule of Section 3.3.
4. Exits non-zero if SQLcl exits non-zero, or if an error line was seen and `--allow-errors` was not
   given, and prints `[ERROR] first error: <line>` on standard error. If the marker never appears,
   the connect or the database check failed, and the command exits non-zero.

There is no `session.sql`, no `compile_schema` and no `check_invalid`. Query mode runs queries and
small statements, not build steps.

The failure rule reads the output. A data line that starts with `ORA-`, for example, fails the run.
`--allow-errors` covers a caller that returns such text. `query.sh` keeps its own copy of the rule
for `awk`, because macOS `awk` does not support `\b`. The offline tests run both copies against the
same lines.

A SQL error makes SQLcl exit with code 2, the same code as a guard refusal. `query.sh` passes
SQLcl's code on unchanged.

SQLcl pads column values with spaces, even with `pagesize 0`, as the direct calls did. A caller that
captures a value adds `set trimout on`.

#### 3.7.4 Secrets

Callers rely on this section to pass keys and passwords.

- Query mode writes no log file and no run history.
- It writes no temporary file holding the SQL, its arguments or its output. The SQL and the output
  pass through pipes only.
- It prints nothing on the terminal except the caller's own output and the lines before the marker,
  which come from `connect.sql` and hold no SQL.
- The only file written is the guard's `tmp/guard_<run id>.sql`, which holds the connection name
  and the expected database, and is deleted when the command ends.
- SQLcl echo stays off, so the SQL text is not printed.

#### 3.7.5 Out of scope

Scripts that save a wallet or write the connection map with `sql /nolog` and `set cloudconfig`, and
ADMIN scripts that create schemas, keep calling SQLcl directly.

### 3.8 Rule: connect only through the runner

Agents and scripts connect to a ROAD database only through `bin/run-sql.sh`: a normal run for a
script that changes the database, `--query` for anything that reads a value or runs a short
statement. This includes ad-hoc reads during development. Direct `sql -name`, `sql user/password@`
and `connect` calls are not used, except for the cases in Section 3.7.5.

When query mode is tagged, this rule is added to:

- `road-atlas/AGENTS.md`, which every agent reads before working in any ROAD repository;
- `skills/sql-runner/SKILL.md`, the agent skill installed with the runner.

## 4. Conventions for scripts

These need no runner code.

### 4.1 Drivers

A driver lists `@` calls in order, and brackets each call with `log.sql`:

```sql
@bin/sql/log BEGIN deploy/create/10_tables/items.sql
@deploy/create/10_tables/items.sql
@bin/sql/log END deploy/create/10_tables/items.sql

@bin/sql/log BEGIN deploy/create/70_package_bodies/item_api.sql
@deploy/create/70_package_bodies/item_api.sql
@bin/sql/log END deploy/create/70_package_bodies/item_api.sql
```

The caller runs the driver with one runner call, so the whole tree runs in one session. That
saves a new session for every script: about 3 seconds on quoratedb and about 20 seconds on a far
database. A driver may call other drivers in the same way. Paths are written from the project
root. For a driver with many children, a script may generate these lines.

### 4.2 What the log shows

The session runs with `echo off`, so the log does not repeat the text of each statement, which
for package bodies would make it very large. The `BEGIN` and `END` lines show which file produced
the output between them, and when each file started and finished. SQLcl's `set timing on` times
each statement inside a file.

A failed run has a `BEGIN` with no `END` for the file that failed, which the runner reports as
the failed step (Section 3.4). SQLcl's own error report also names the file and line, as
`Error starting at line : <n> File @ <path>`, whether or not the driver logs.

The call to `log.sql` must be its own line in the driver, with the file name written out. A
wrapper script that takes the file name as `&1` and calls it does not work: the nested call
overwrites `&1`, so the `END` line shows the wrong name.

### 4.3 Configuration

Values such as schema names live in bind variables, set once in a script such as
`config/<env>.sql` that the driver includes:

```sql
var app_schema varchar2(128)
begin
    :app_schema := 'ROAD_TRACKER';
end;
/
```

Scripts read them as `:app_schema`. A bind variable cannot name an object in DDL, so a script that
needs a configured name in DDL builds the statement in PL/SQL. Scripts that run as the schema owner
need no schema prefix, because the saved connection logs in as that schema.

### 4.4 More than one connection

A driver that works in more than one schema or database calls `@bin/sql/connect <saved
connection>` for each, in the same SQLcl process. When the list of schemas comes from
configuration, a PL/SQL block writes the calls with `dbms_output`, the script spools them to
`tmp/`, and then runs the spooled file with `@`.

### 4.5 Guards and checks

- A script that must run on only one database starts with `@bin/sql/check_target <USER>
  <DATABASE>`. That would have stopped the 9 November credential run against QuorateDB.
- A script that creates objects can end with `@bin/sql/check_object` for each one it must leave
  valid.
- A build from empty starts with `@bin/sql/check_empty`.

## 5. Tests

Each file in `bin/sql/` has its own test, run in `sql_runner_dev` on roadkitdb, that calls it alone
with `sql -name sql_runner_dev @bin/sql/<file>` and checks what it prints or raises. The tests
drop every object they create. `compile_schema` and `check_invalid` are tested with a package body
that does not compile and with a dependent package invalidated by a table change. A run that
starts with an invalid object shows the `WARN` line and the mark. A run that fixes it succeeds.

`make test` stays offline and covers the shell: the session text of Section 3.2, each failure line
of Section 3.3, and the console lines of Section 3.4 with and without `BEGIN` lines.

Tests for the connection guard (Section 3.6):

- `guard.sh`, offline: a name not in the map, a `prod` and a `prod_` environment with and without
  `ALLOW_PROD_SQL=yes`, a map with `protected=yes`, and a map without `expect_db`.
- In `sql_runner_dev`: a driver that connects to a refused name ends before the connect, a wrong
  `expect_db` raises `ORA-20992`, and a matching part of the database name passes.

Tests for query mode (Section 3.7), offline with a stub SQLcl:

- `query.sh` started directly is refused with exit code 2.
- A connection not in the map, and a protected one without `ALLOW_PROD_SQL=yes`, are refused before
  SQLcl starts.
- Output after the marker reaches standard output unchanged, and lines before it go to standard
  error.
- An error line gives a non-zero exit code and the first error on standard error. `--allow-errors`
  gives 0.
- After a run whose SQL holds a marker secret, no file under the project, `tmp/` or the logs folder
  contains it.

In `sql_runner_dev`: a query returns a real value; a wrong `expect_db` is refused before the
caller's SQL runs; `&1` reaches the SQL.

## 6. Size

Ten SQL files and `guard.sh` in `bin/sql/`, 136 lines in all. About 30 lines change in
`bin/run-sql.sh`. The installer copies `bin/sql/`, including `guard.sh`, and must set it executable.

## 7. Not in this specification

The five-field header, warn and require modes, the step script, substitution variables, the lint
and convert tools, and changes to the history schema are dropped. Installing the runner once
instead of copying it, and dropping the `GIT_DIRTY` record remain
separate decisions.

## 8. Open questions and spikes

1. **Spike 1, done 16 December: cost of a connect inside the session.** Five new `sql -name`
   sessions, against five `disconnect` and `connect -name` pairs in one session, from Simon's Mac:

   | Database | New session (median) | Each extra connect in one session |
   |---|---|---|
   | roadkitdb | 2.55 s | 1.22 s |
   | adbdemo02 | 2.45 s | 1.15 s |
   | quoratedb | 2.52 s | 1.31 s |
   | adbdemo | 10.29 s | 9.28 s |

   A connect inside the session saves about 1 second, the time SQLcl takes to start. The rest is the
   connection itself. On adbdemo, a far database, that is about 9 seconds. A driver that stays in
   one schema saves a whole session for each script. A driver that visits many schemas saves only
   about 1 second for each.
2. **Spike 2, done 16 December: a failed connect inside the session.** Tested with an unknown saved
   connection name. The results are in Section 3.6.2. A wrong password was not tested, because that
   needs a saved connection with a wrong password.
3. **Spike 3, done 16 December: host commands inside the session.** A host command sees the
   runner's exported variables, and a file it writes runs with `@` in the same session. A host
   command runs in the directory of the running script (Section 3.6.1). SQLcl expands `$NAME` in an
   `@` path. It reads `&&` in a host line as a substitution variable.
4. **Paths with spaces.** The runner passes `@<script>` to SQLcl unquoted, so a script whose path
   contains a space fails with SP2-0310. This was true before version 0.4.
5. Should `check_invalid` at the end of every run fail a schema that already held invalid objects
   before the run? Decided 17 December: yes. Version 0.5 also reports them before the run and marks
   them in the failure lines (Section 3.2).

## 9. Requests from ai-live-hub, 16 December 2026

ai-live-hub asked for five changes so it can install v2 unchanged
(`ai-live-hub/docs/sql-runner-v2-adoption.md`). Two are in this version. Three need no runner
change.

| Request | Answer |
|---|---|
| Protected targets, including connects inside a session | Section 3.6.1. |
| Expected database after every connect, with a match on part of the name | Section 3.6.3. |
| Choice of connection map, and a connection prefix for each database | Already supported: `SQL_RUNNER_CONFIG` names the map. A wrapper can set it from `LIVEHUB_CONF`. A prefix is part of the connection names in the map, so the runner does not need it. |
| Rendering `{{SETTING}}` placeholders, and refusing to render for a protected map | Stays in the repository. A wrapper renders into `tmp/` and calls the runner on the result. The wrapper refuses to render when the map holds `protected=yes` or the environment is protected. |
| Installer keeps a repository's own files | Done in `3fce3cc`. The installer copies only `bin/run-sql.sh`, `bin/db-history-*.sh` and `bin/sql/`. A repository keeps its guards in its own files, not in `bin/run-sql.sh`. |

ai-live-hub also asked for `check_invalid` to run only at the end of a part, because a later script
sometimes fixes objects an earlier one left invalid. `check_invalid` runs once, at the end of a
runner call. Once a part is a driver, a later script in it runs before the check. The six runs that
would have failed were separate runner calls.

When version 0.4 is built and its spikes are done, sql-runner is tagged `v2.0.0`, and PATTERNS.md and
atlas ledger entry B-06 are updated. ai-live-hub pins its install to the tag.
