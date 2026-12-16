# run-sql v2: minimal specification

**Version:** 0.3 (draft)
**Date:** 2026-12-15
**Status:** Approved on 16 December 2026. Built in `bin/run-sql.sh` and `bin/sql/` (`b5f6644`). It replaces `run-sql-v2-spec-v1.md`. Open questions are in Section 8.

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
| `connect.sql` | `@bin/sql/connect <saved connection>` | Runs `connect -name <saved connection>`, then `alter session disable parallel dml`, then prints `[INFO] CONNECTED <user>@<database>`. |
| `log.sql` | `@bin/sql/log BEGIN <name>` | Prints `<date and time> BEGIN <name>` (or `END`) with a host `echo`. It makes no database call. |
| `compile_schema.sql` | `@bin/sql/compile_schema` | If any object in `USER_OBJECTS` is invalid, runs `dbms_utility.compile_schema(user, compile_all => false)`. Otherwise does nothing. |
| `check_invalid.sql` | `@bin/sql/check_invalid` | If any object is invalid, prints each one with its `USER_ERRORS` rows and raises `ORA-20990`. |
| `check_object.sql` | `@bin/sql/check_object <TYPE> <NAME>` | Raises `ORA-20991` if the object does not exist or is invalid. `TYPE` with a space, such as `PACKAGE BODY`, is quoted. |
| `check_target.sql` | `@bin/sql/check_target <USER> [<DATABASE>]` | Raises `ORA-20992` if the session's user, or database name, is not the one given. |
| `check_empty.sql` | `@bin/sql/check_empty` | Raises `ORA-20993` if the schema holds any object. Used before a build from empty. |

Each file is under 20 lines.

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

## 6. Size

Eight files of under 20 lines each in `bin/sql/`. About 30 lines change in `bin/run-sql.sh`. The
installer copies `bin/sql/`.

## 7. Not in this specification

The five-field header, warn and require modes, the step script, substitution variables, the lint
and convert tools, and changes to the history schema are dropped. Installing the runner once
instead of copying it, a read mode for ad-hoc queries, and dropping the `GIT_DIRTY` record remain
separate decisions.

## 8. Open questions

1. Does `connect -name` inside a SQLcl session started with `/nolog` take as long as `sql -name`
   on a far database? It should, but it has not been measured.
2. Should `check_invalid` at the end of every run fail a schema that already held invalid objects
   before the run? Section 3.2 says yes, so that they get fixed.
