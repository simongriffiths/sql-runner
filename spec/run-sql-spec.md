# run-sql.sh Specification
**Version:** 2.1  
**Status:** Current. Describes sql-runner `v2.1.0`

This is the full specification of the runner: its arguments, checks, logs and exit codes. Other
repositories link to it and do not keep their own copy. `run-sql-v2-minimal.md` records the design of
version 2, the reasons for it, and the conventions for scripts (its Section 4). If the two differ, this
document is the current rule.

---

## 1. Purpose

`run-sql.sh` is the single approved shell entry point for executing SQL scripts through SQLcl in a controlled, repeatable, and observable way.

It must provide:

- Deterministic script execution
- Consistent log creation
- Strict propagation of SQLcl exit codes
- Environment-to-connection resolution
- Two log levels: `normal` and `debug`
- A query mode for reading values

It is intended to be used by developers, Codex, and CI/CD automation.

---

## 2. Scope

`run-sql.sh` is responsible for:

- Validating input arguments
- Resolving the target environment to a SQLcl connection name
- Creating run log files
- Invoking SQLcl in a consistent way
- Checking the connection against the connection map before use
- Recompiling the schema and failing the run if any object is invalid
- Ensuring SQL and OS errors return non-zero
- Returning the final process exit code to the caller

`run-sql.sh` is not responsible for:

- Inferring deployment dependencies
- Discovering artifact order
- Modifying SQL scripts dynamically
- Embedding credentials
- Parsing business-level test output
- Provisioning CONNMGR connections

---

## 3. Command-Line Interface

```bash
bin/run-sql.sh --env <env> --script <file.sql> [--log-level normal|debug]
bin/run-sql.sh --query (--env <env> | --connection <saved connection>) [--script <file.sql>] [--allow-errors] [-- <args>]
```

Sections 3.1 to 3.3 describe a normal run. Section 3.4 describes query mode.

### 3.1 Required Arguments

`--env <env>`  
Logical environment name.

`--script <file.sql>`  
Path to the SQL script to execute, absolute or relative to project root.

### 3.2 Optional Arguments

`--log-level normal|debug`  
Controls whether SQLcl output is also shown on the console.  
Default: `normal`

### 3.3 Invalid Usage

If required arguments are missing, unknown options are supplied, or values are invalid (including an unrecognised `--log-level` value), the script must:

- Print usage to stderr
- Exit with code 2

### 3.4 Query Mode

`--query` runs a script or short statement and returns its output to the caller. Use it to read a value, or for a short statement in a shell script. Use a normal run for a script that changes the database, because query mode writes no log and no run history.

```bash
bin/run-sql.sh --query --env dev <<'SQL'
select health_api.get_status from dual;
SQL
```

- The SQL comes from standard input, or from the file named by `--script`.
- `--env` names an environment in the connection map. `--connection` names a saved connection, which must also be in the map.
- Values after `--` become `&1`, `&2` and so on. A value cannot contain a double quote or a line break.
- Query output goes to stdout. Connection messages go to stderr.
- The connection guard (Section 5.1) and the failure rules (Section 9) apply. Query mode does not recompile the schema or check for invalid objects.
- `--allow-errors` continues after SQL errors. A failed connection still fails the run.

---

## 4. Configuration Block

The script must define a clearly marked configuration block near the top:

```bash
# --- Configuration ---
SQLCL_BIN="${SQLCL_BIN:-sql}"
```

`SQLCL_BIN` defaults to `sql` but can be overridden by setting the environment variable before invocation. This supports non-standard install paths and CI environments without modifying the script.

---

## 5. Environment Resolution

The script must not accept raw connection strings.

It must resolve logical environments to stored SQLcl saved connections.

The mapping is in `config/connections.conf`, which is not in git. `config/connections.conf.example` is a template:

```
dev=app_dev
test=app_test
prod=app_prod
```

The environment variable `SQL_RUNNER_CONFIG` can name a different file. The keys `protected` and `expect_db` are settings and cannot be used as environment names.

If the file is missing, or the environment is unknown or has no connection, the script must:

- Print a clear error to stderr
- Exit with code 2

### 5.1 Connection Guard

`bin/sql/guard.sh` checks the connection before SQLcl starts. `bin/sql/connect.sql` runs the same check before each connect in the session. The guard refuses:

- a connection that is not in the map
- a protected connection, unless the environment variable `ALLOW_PROD_SQL` is `yes`

A connection is protected when its environment is named `prod` or starts with `prod_`, or when the map contains `protected=yes`.

When the map contains `expect_db=<database name>`, `bin/sql/connect.sql` compares it with the database that was reached, and raises ORA-20992 if they differ. The guard prints a warning when the setting is absent.

---

## 6. Preconditions

Before attempting execution, the script must verify in this order:

1. Required arguments are present and valid
2. The connection map exists and contains the environment
3. The target SQL script exists and is a regular file
4. `$SQLCL_BIN` is available on PATH (`command -v`)
5. The log directory and `tmp/` exist or can be created
6. The connection guard accepts the connection

If any check fails:

| Condition | Exit Code |
|---|---|
| Invalid arguments | 2 |
| Missing connection map or unknown environment | 2 |
| Missing or invalid script | 2 |
| SQLcl binary not found | 127 |
| Log directory creation failure | 2 |
| Connection refused by the guard | 2 |

All errors must print a clear message to stderr. No SQLcl invocation must occur if any precondition fails.

---

## 7. Logging Requirements

### 7.1 Log File Location

Each execution must create one run log file:

```
logs/<env>/runs/<timestamp>_<script_base>_<pid>.log
```

Example:

```
logs/dev/runs/20260418_131455_customer_summary_v_create_12345.log
```

Where:
- `<timestamp>` = `YYYYMMDD_HHMMSS`
- `<script_base>` = `basename` of script path, `.sql` extension stripped, with every character other than a letter, digit or `_` replaced by `_`
- `<pid>` = `$$` (shell PID, which keeps the names of parallel runs different)

The file name without `.log` is the run id. The runner exports it to the session as `SQL_RUNNER_RUN_ID`. A deploy script can use it to record which run built a schema.

### 7.2 Log Directory Creation

The script must create the parent directory using `mkdir -p`. If `mkdir -p` fails, the script must:

- Print a clear error to stderr identifying the path it failed to create
- Exit with code 2
- Not invoke SQLcl

### 7.3 Log Content

Each run log must contain enough information to diagnose execution offline.

Required markers:

```
[INFO] START
[INFO] RUN_ID=<run id>
[INFO] ENV=<env>
[INFO] CONNECTION=<connection_name>
[INFO] SCRIPT=<path as given>
[INFO] SCRIPT_PATH=<absolute path>
[INFO] SCRIPT_SHA256=<hash>
[INFO] GIT_COMMIT=<short hash>
[INFO] GIT_DIRTY=true|false
[INFO] LOG_LEVEL=<level>
[INFO] TIMESTAMP=<timestamp>
[INFO] LOG_FILE=<path>
[ACTION]
<SQLcl output>
[OUTCOME]
STATUS=SUCCESS|FAILURE
SQLCL_EXIT=<code>
[INFO] SQLCL_EXIT=<code>
[INFO] END
```

Full raw SQLcl output (stdout and stderr merged) must also be written to the log in both modes.

### 7.4 Console Behaviour

**normal**

Console output is concise. The runner prints lifecycle messages via `echo`:

- Start
- Environment and connection name
- Script path
- Log file path
- Final success or failure
- On failure, the failed step, the first error and the log path
- Final exit code

The failed step is known only when the script marks its steps with `bin/sql/log.sql`, as the deploy scripts do.

SQLcl output is written to the log file only — not to the console in normal mode.

**debug**

Console output additionally includes full SQLcl output via `tee`.

---

## 8. SQLcl Invocation Contract

### 8.1 Invocation Pattern

The runner starts SQLcl in the project root without a connection, and drives it with a here-doc. Every run is one session:

```bash
"${SQLCL_BIN}" /nolog 2>&1 <<EOF
@bin/sql/session
@bin/sql/connect ${CONNECTION}
@bin/sql/compile_schema
@bin/sql/check_invalid WARN
@${SCRIPT_PATH}
@bin/sql/compile_schema
@bin/sql/check_invalid FAIL
exit success
EOF
```

| Script | What it does |
|---|---|
| `session.sql` | Sets `whenever oserror` and `whenever sqlerror` to `exit failure rollback`, `feedback on`, `timing on`, `serveroutput off`, `define off` and `sqlblanklines on` |
| `connect.sql` | Runs the guard, connects, checks `expect_db` and disables parallel DML for the session |
| `compile_schema.sql` | Recompiles the schema |
| `check_invalid.sql WARN` | Lists objects that are invalid before the script runs |
| `check_invalid.sql FAIL` | Raises ORA-20990 if any object is invalid, including one that was invalid before the run |

A script that prints with `dbms_output` turns `serveroutput` on itself.

### 8.2 stderr Handling

stderr must be merged into stdout before the pipe (`2>&1`) so that all output, including connection errors and OS-level failures, is captured in the log.

### 8.3 Exit Code Capture

The output of the session is piped to `tee`. The runner reads SQLcl's exit code from `PIPESTATUS[0]` immediately after the pipeline, before any other shell command executes.

### 8.4 tee Behaviour by Log Level

**normal:** SQLcl output is directed to the log file only. `tee` writes to the log; console output from SQLcl is suppressed. Runner lifecycle messages are printed separately via `echo`.

**debug:** `tee` writes to both the log file and stdout, making full SQLcl output visible on the console.

### 8.5 set define off

`session.sql` sets `set define off` for every normal run. Scripts must not rely on SQLcl substitution variables (`&var`). Any script that genuinely requires substitution variable behaviour must explicitly include `set define on` at its own top.

---

## 9. Exit Code Semantics

The runner returns a non-zero SQLcl exit status unchanged. When SQLcl returns 0 but the log contains an error, the runner returns 1.

| Condition | Exit Code |
|---|---|
| Success | 0 |
| SQL/PLSQL error | non-zero (from `exit failure`) |
| Invalid object in the schema after the run | non-zero |
| Error in the output while SQLcl returned 0 | 1 |
| OS error | non-zero |
| Invalid arguments | 2 |
| Missing script | 2 |
| Missing connection map or unknown environment | 2 |
| Connection refused by the guard before SQLcl starts | 2 |
| Log directory creation failure | 2 |
| SQLcl binary not found | 127 |
| Saved connection failure | non-zero (treated as SQL/OS error) |

Rules:

- The exit code does not carry the Oracle error number. An exit code keeps only the low 8 bits, so `exit sql.sqlcode` returns 0 for an error whose number is a multiple of 256, such as ORA-01536. Read the error in the log
- `PIPESTATUS[0]` gives SQLcl's exit code and not `tee`'s
- No "success with warnings" mode
- No mode where a non-zero SQLcl result is reported as success
- The runner treats a run as failed if SQLcl returns 0 and a line of the log starts with an `ORA-`, `PLS-` or `SP2-` error, `Unknown connection`, `Unknown Command`, or a guard or connection failure message

---

## 10. Saved Connection Failures

If the named saved connection does not exist or the connection attempt fails:

- `bin/sql/connect.sql` prints `[ERROR] CONNECT FAILED` and ends the session with a failure
- The runner will receive a non-zero exit code
- The error output will be captured in the log
- The runner will report failure with the SQLcl exit code
- No retry or fallback is attempted

Saved SQLcl connections are a prerequisite. The runner does not create or validate them beyond attempting to connect. To save one, start `sql /nolog` and run this at the SQLcl prompt:

```
conn -cloudconfig <path to wallet zip> -save app_dev -savepwd <user>/<password>@<tns_alias>
```

---

## 11. Script Execution Semantics

The runner executes exactly one target script per invocation.

It does not inspect the contents of the script beyond recording its SHA-256. It ignores a comment `INTENT` block. It does check the state of the schema before and after the script (Section 8.1).

The runner may execute:

- An artifact script (`db/tables/customer.create.sql`)
- An orchestration script (`deploy/create/00_full.sql`)

It does not decide which is correct — that is the caller's responsibility.

---

## 12. Security Requirements

The runner must not:

- Embed database passwords
- Print credentials to console or log
- Accept raw connection strings on the command line

The runner must use named SQLcl CONNMGR connections only.

Output is written to the log in both modes. A script that handles a sensitive value must not print it. If a statement that contains the value could fail, use query mode, which writes no log, because SQLcl prints a failing statement.

---

## 13. Portability Assumptions

Version 1 assumes:

- Unix-like shell environment
- Bash available
- `set -o pipefail` and `PIPESTATUS` supported (bash 3.1+)
- SQLcl installed and resolvable via `$SQLCL_BIN`
- Writable local filesystem for logs

Cross-platform support for Windows is out of scope for version 1.

---

## 14. Observability Requirements

After any run it must be possible to answer:

- Which environment was targeted?
- Which script ran?
- What connection name was used?
- When did it run?
- Where is the full log?
- What exit code did SQLcl return?

These are the minimum observability requirements and are satisfied by the log content spec in Section 7.3.

---

## 15. Internal Structure

`bin/run-sql.sh` works in this order:

```
1.  set -euo pipefail, configuration, usage()
2.  Hand over to bin/sql/query.sh when --query is given
3.  Argument parsing and validation
4.  Environment resolution from the connection map
5.  Checks that the script and SQLcl exist
6.  Run id and log path; log directory and tmp/ created
7.  Connection guard
8.  Log header
9.  SQLcl session (here-doc and tee)
10. Exit code from PIPESTATUS[0], then the search for errors in the log
11. Outcome written to the log and the console
12. Run indexed in .codex/db-history.sqlite when sqlite3 is installed
13. Exit with the result
```

---

## 16. Example Flows

### Successful Run

```bash
run-sql.sh --env dev --script db/views/customer_summary_v.create.sql --log-level normal
```

Expected outcome:

1. Arguments validated
2. `dev` resolved to `app_dev`
3. Script existence confirmed
4. `$SQLCL_BIN` confirmed on PATH
5. Log directory created if needed, with the log path `logs/dev/runs/20260418_131455_customer_summary_v_create_12345.log`
6. Connection accepted by the guard
7. SQLcl session run: connect, recompile, script, recompile, check for invalid objects
8. `SQLCL_EXIT=0` captured
9. Concise success summary printed to console
10. Exit 0

### Failed Run (SQL Error)

```bash
run-sql.sh --env dev --script db/views/bad_view.create.sql --log-level normal
```

Suppose script fails with ORA-00942.

Expected outcome:

1. SQLcl exits non-zero via `whenever sqlerror exit failure rollback`
2. Full output captured in log including ORA- error
3. `SQLCL_EXIT=<non_zero>` captured
4. `[INFO] SQLCL_EXIT=<non_zero>` written to log
5. Concise failure summary printed to console
6. Runner exits with the same non-zero code

---

## 17. Acceptance Criteria

`run-sql.sh` is acceptable for version 1 if all of the following are true:

- It rejects invalid arguments cleanly (exit 2)
- It resolves logical environments to named SQLcl saved connections
- It writes logs to `logs/<env>/runs/<timestamp>_<script_base>_<pid>.log`
- It supports `normal` and `debug` log levels
- It sets `WHENEVER SQLERROR` and `WHENEVER OSERROR` before the target script runs
- It takes the exit code from `PIPESTATUS[0]` immediately after the pipeline
- It returns a non-zero SQLcl exit code unchanged
- It fails a run that leaves an invalid object, or whose log contains an error
- It refuses a protected connection, or one that is not in the connection map
- It never reports success on a non-zero SQLcl result
- It exposes enough information for offline diagnosis (Section 7.3)
- It never embeds or prints credentials

---

## 18. Deferred Features (v2+)

- JSON summary output
- Expected-failure mode
- Retries for transient connection failures
- Multi-script execution in one call
- Artifact metadata awareness
- Structured parsing of `[PASS]`/`[FAIL]` markers
- `bin/setup-connections.sh` for CONNMGR provisioning

---

## 19. Minimal Behaviour Summary

`run-sql.sh` is a strict SQLcl wrapper that executes one script against one named environment, checks the schema for invalid objects, writes a log for the run, and returns zero only when the run succeeded. Its query mode reads values without writing a log.
