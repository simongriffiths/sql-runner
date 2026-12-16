# run-sql v2: minimal specification

**Version:** 0.4 (draft)
**Date:** 2026-12-16
**Status:** Version 0.3 approved on 16 December 2026 and built in `bin/run-sql.sh` and `bin/sql/` (`b5f6644`). It replaces `run-sql-v2-spec-v1.md`. Version 0.4 adds the connection guard (Section 3.6) and is not built. Open questions are in Section 8.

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
`sql -name sql_runner_dev @bin/sql/check_invalid.sql`, and included from any script as
`@bin/sql/<file>`, because the runner starts SQLcl in the project root. Files that take
parameters switch `set define on` around the lines that use `&1`, and switch it off again, so
`&` stays literal in the scripts they are called from.

| File | Called as | What it does |
|---|---|---|
| `session.sql` | `@bin/sql/session` | Sets `whenever oserror` and `whenever sqlerror exit failure rollback`, `feedback on`, `timing on`, `serveroutput off`, `define off`, `sqlblanklines on`. |
| `connect.sql` | `@bin/sql/connect <saved connection>` | Runs the connection guard (Section 3.6), disconnects, runs `connect -name <saved connection>`, checks the database reached (Section 3.6), then runs `alter session disable parallel dml` and prints `[INFO] CONNECTED <user>@<database>`. |
| `log.sql` | `@bin/sql/log BEGIN <name>` | Prints `<date and time> BEGIN <name>` (or `END`) with a host `echo`. It makes no database call. |
| `compile_schema.sql` | `@bin/sql/compile_schema` | If any object in `USER_OBJECTS` is invalid, runs `dbms_utility.compile_schema(user, compile_all => false)`. Otherwise does nothing. |
| `check_invalid.sql` | `@bin/sql/check_invalid` | If any object is invalid, prints each one with its `USER_ERRORS` rows and raises `ORA-20990`. |
| `check_object.sql` | `@bin/sql/check_object <TYPE> <NAME>` | Raises `ORA-20991` if the object does not exist or is invalid. `TYPE` with a space, such as `PACKAGE BODY`, is quoted. |
| `check_target.sql` | `@bin/sql/check_target <USER> [<DATABASE>]` | Raises `ORA-20992` if the session's user is not the one given, or the database name does not contain the one given. The database match ignores case. |
| `check_empty.sql` | `@bin/sql/check_empty` | Raises `ORA-20993` if the schema holds any object. Used before a build from empty. |

| `guard.sh` | `host bin/sql/guard.sh <saved connection>`, from `connect.sql` | Decides whether the connection may be used (Section 3.6.1). It writes a one-line SQL file that `connect.sql` then runs. |

Each file is under 20 lines. `guard.sh` is a shell script because the guard must run before any database is connected.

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
@<script>
@bin/sql/compile_schema
@bin/sql/check_invalid
exit success
```

The last two lines replace the `USER_ERRORS` query. An object left invalid by any run fails every
later run in that schema until someone fixes it.

### 3.3 Outcome

A run is FAILURE if SQLcl exits with a code other than 0, or the log has a line that starts with:

- `ORA-`, `PLS-`, `SP2-` or `Unknown connection` (as today);
- `SQL Error: ORA-`, `SQL Error: PLS-` or `SQL Error: SP2-`, which is how SQLcl reports an
  error in a SQL statement;
- `Unknown Command`. SQLcl prints this for a line it cannot parse, does not act on
  `whenever sqlerror`, and carries on, so today such a run is logged as SUCCESS.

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
files. Run alone in SQLcl, the guard uses `config/connections.conf` and a file name without a run id.

#### 3.6.2 Disconnect first

`connect.sql` runs `disconnect` before `connect -name`. If the connect then fails, the session is
connected to nothing, and no later script can run in the schema it left. The failure prints a line
that Section 3.3 counts as FAILURE.

#### 3.6.3 Database reached

A map may hold the line `expect_db=<name>`, for example `expect_db=ADBDEMO02`. After each connect,
`connect.sql` checks that the database name contains it, ignoring case, and raises `ORA-20992`
otherwise. Autonomous Database names start with a generated prefix, such as
`G04882E973A17CF_ADBDEMO02`, so a whole-name match would need that prefix in every map. A map
without `expect_db` gets no check, and the guard prints `[WARN] no expect_db in <map>`.

`expect_db` belongs to the map, because a map lists the connections of one database. A repository
with two databases, such as ai-live-hub, keeps a map for each one.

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
that does not compile and with a dependent package invalidated by a table change.

`make test` stays offline and covers the shell: the session text of Section 3.2, each failure line
of Section 3.3, and the console lines of Section 3.4 with and without `BEGIN` lines.

Tests for the connection guard (Section 3.6):

- `guard.sh`, offline: a name not in the map, a `prod` and a `prod_` environment with and without
  `ALLOW_PROD_SQL=yes`, a map with `protected=yes`, and a map without `expect_db`.
- In `sql_runner_dev`: a driver that connects to a refused name ends before the connect, a wrong
  `expect_db` raises `ORA-20992`, and a matching part of the database name passes.

## 6. Size

Eight SQL files of under 20 lines each, and `guard.sh`, in `bin/sql/`. About 30 lines change in
`bin/run-sql.sh`. The installer copies `bin/sql/`, including `guard.sh`, and must set it executable.

## 7. Not in this specification

The five-field header, warn and require modes, the step script, substitution variables, the lint
and convert tools, and changes to the history schema are dropped. Installing the runner once
instead of copying it, a read mode for ad-hoc queries, and dropping the `GIT_DIRTY` record remain
separate decisions.

## 8. Open questions and spikes

1. **Spike: cost of a connect inside the session.** Measure `connect -name` inside one session
   against a new `sql -name` session, on adbdemo02 and on quoratedb. ai-live-hub measured 1.5 to
   3.4 seconds for a new session on adbdemo02. The saving for drivers that connect to many schemas
   depends on this.
2. **Spike: a failed connect inside the session.** With and without `disconnect` first, connect to
   a saved connection with a wrong password, then run a query. Record what SQLcl prints, whether
   `whenever sqlerror` ends the session, and which schema the query runs in. Section 3.6.2 assumes
   that after `disconnect` the query runs nowhere.
3. **Spike: host commands inside the session.** Confirm that `host bin/sql/guard.sh` sees the
   runner's environment (`SQL_RUNNER_CONFIG`, `ALLOW_PROD_SQL`, `SQL_RUNNER_RUN_ID`), and that the
   file it writes can be run with `@` in the same session.
4. Should `check_invalid` at the end of every run fail a schema that already held invalid objects
   before the run? Section 3.2 says yes, so that they get fixed. On 16 December, seven dev schemas
   held none.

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
