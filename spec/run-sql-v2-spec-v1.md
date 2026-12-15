# run-sql v2 Specification: intent header, steps and checks

**Version:** 0.3 (draft)
**Date:** 2026-12-15
**Repository:** `sql-runner`
**Status:** Draft for review. Not built. Open questions are in Section 17. The build order is in
Section 19.

---

## 1. Purpose

This specification changes how `bin/run-sql.sh` treats each SQL script. Today the runner copies a
free-text INTENT block into the log and acts on none of it. In v2 the runner reads a short header of
fixed fields, checks them before it connects, and acts on each one.

It also adds four things:

- **Steps.** A tree of scripts runs in one SQLcl session. The log shows where each leaf script
  begins and ends, how long it took, and whether it left new invalid objects.
- **A compile check.** After each script that changes objects, the runner recompiles invalid
  objects and fails the run if the script left any new ones.
- **Configuration through substitution variables.** Schema names and similar values are set once
  per environment and kept out of the scripts.
- **A first-error line.** On failure the runner prints the first error and the log path.

The log file remains the source of truth. The SQLite history remains a query surface that can be
rebuilt from the logs.

---

## 2. Scope

### 2.1 In scope

- The intent header: its format, its fields and how the runner uses them (Sections 5 and 6)
- Configuration files of substitution variables (Section 7)
- Runs of a single script, and runs of a tree of scripts in one session (Sections 8 and 9)
- Per-step timing (Section 9.4)
- The compile check and the expected-objects check (Sections 10 and 11)
- The outcome, exit codes and first-error line (Section 12)
- Log format and run history changes (Sections 13 and 14)
- Tools and a timetable for moving existing scripts to the new header (Section 15)
- Offline tests (Section 16)

### 2.2 Out of scope

- Generating upgrade scripts, Liquibase and SQLcl `project`. Upgrades stay as scripts developed in
  dev and run through the runner.
- Checking live's schema against a release before an upgrade. That is a separate specification. It
  can run as an ordinary runner script.
- Versioned schemas and cutover. Section 7 makes them easier but does not build them.
- The SQLcl MCP server. All SQL reaches a database through the runner.
- The changes listed in Section 17.2, which are decided separately.

---

## 3. Background and constraints

These facts come from the review of run logs and transcripts on 14 December 2026. They shaped the
design.

1. **The INTENT block is not used as intended.** 86% of 18,212 logged runs have one. Agents ran
   about 60 history searches during builds, against 3,070 runner calls. The defect research of
   12 December found no intent that named a defect clearly enough to use. The blocks fill 7.1% of
   ai-live-hub's SQL lines and up to 18.7% of aida's. The build-evidence review recommends dropping
   them. v2 keeps only fields the runner acts on.
2. **The runner has logged failed runs as SUCCESS.** Five defect register entries (D-322, D-343,
   D-360, D-482, D-499) are silent failures of the runner itself. The fix of 7 December (`dee9eab`)
   fails any log line that starts with `ORA-`, `PLS-` or `SP2-`. It does not cover compile errors.
3. **The current USER_ERRORS check cannot attribute errors.** It lists every error in the schema
   after each run, so an invalid object left by an earlier run appears in every later log. 2,875
   runs logged as SUCCESS show compile errors in that section, 89 of them since `dee9eab`.
4. **A DDL change can invalidate other objects without writing to USER_ERRORS.** Altering a table
   invalidates the packages that use it. They show `STATUS = 'INVALID'` in `USER_OBJECTS` until
   something compiles them.
5. **Each runner call starts a new SQLcl process.** Chained runs start a median of 5 seconds apart,
   and the SQL they run often takes under 1 second. ai-live-hub's `bin/deploy.sh` calls the runner
   once per script so that it can report each step. The cost of a new session depends on where
   the database is. On 15 December 2026, connecting from London to an ADB in us-sanjose-1
   (adbdemo) took about 20 seconds, and a select after that returned with no noticeable delay.
   In ai-live-hub's build to that database, starting SQLcl and connecting took about a third of the
   time: about 9 seconds for each of 74 scripts in three demo parts that took 33 minutes in all. A
   full build makes more than 400 such connections.
   Measurements that day showed where a connection's time goes. Starting SQLcl without connecting
   took 0.8 seconds, and a TLS handshake 0.66 seconds. A packet capture of one connect and exit
   showed 57 round trips over 19.5 seconds, nearly all of it spent waiting on the database. About
   15 round trips were TLS, Oracle Net, login and the proxy switch. About 40 were small calls that
   SQLcl makes in every new session before the first statement: NLS parameters, the database
   version, `v$parameter`, `dbms_metadata.set_transform_param` and a DDL-settings block,
   `dbms_output.disable` and `SET_MODULE`. An idle session read through `v$sesstat` had made 104
   user calls and 69 executions before its first statement. At a 20 ms round trip this setup costs
   under a second. At 150 to 500 ms it costs most of the 20 seconds. Fewer sessions therefore save
   most on a far database.
6. **Scripts were run against the wrong database.** On 9 November the OpenAI credential script ran
   twice against QuorateDB when it was meant for RoadkitDB.
7. **Schema names are written into scripts.** 49 tracked road-tracker files name their schemas with
   a prefix such as `road_tracker.`.
8. **`&` cannot be the substitution character.** JSON, URLs and data strings contain `&`, which is
   why the runner sets `set define off` today. Section 7.3 covers the replacement character.
9. **An undefined substitution variable makes SQLcl prompt for a value.** The runner feeds SQLcl
   from a heredoc, so a prompt would read the next line of the session as the value. When the
   session comes from a file and stdin is empty, SQLcl 26.3 prints `Substitution cancelled`, ends
   the session and exits 0, with no `ORA-` line. Only the missing `[RUN] END` line (Section 12.1)
   would show the failure.
10. **SQLcl continues a command onto the next line when the line ends in a hyphen.** A `prompt` line
    that ends in `-` swallows the line after it.

---

## 4. Terms

- **Leaf.** A script that does one piece of work and calls no other script.
- **Phase script.** A script that calls leaves, or other phase scripts, in order.
- **Root script.** The top phase script of a deploy chain, such as `deploy/create/00_full.sql`.
- **Tree run.** A runner call whose script is a phase or root script. It runs in one session.
- **Leaf run.** A runner call whose script is a leaf.
- **Step.** One script called through the step script (Section 9.2). In a leaf run the leaf is the
  only step.

---

## 5. The intent header

### 5.1 Format

Every script opens with its header, before any statement or other command. Comments and blank lines
may come before it. Each line is a SQLcl `prompt` command, so the header is printed into the log at
the moment the script starts.

```sql
prompt [INTENT] Purpose: Add the item status history table.
prompt [INTENT] Runs on: dev, test, prod
prompt [INTENT] Changes objects: yes
prompt [INTENT] Destructive: no
prompt [INTENT] Expected objects: TABLE ITEM_STATUS_HISTORY, PACKAGE BODY ITEM_API
```

The header ends at the first line that is not a `prompt [INTENT]` line, a comment or a blank line.

### 5.2 Fields

| Field | Required | Values | Used for |
|---|---|---|---|
| `Purpose` | Yes | One line of text, at most 200 characters | Run listings and the log |
| `Runs on` | Yes | Comma-separated environment names from `config/connections.conf`, or `all` | Section 6.3 |
| `Changes objects` | Yes | `yes` or `no` | Sections 6.2 and 10 |
| `Destructive` | Yes | `yes` or `no` | Section 6.4 |
| `Expected objects` | No | Comma-separated `TYPE NAME` pairs, or `none` | Section 11 |

`Changes objects: no` means the script creates, alters, drops and compiles nothing by any route.
That includes `execute immediate` and API calls such as `dbms_cloud.create_external_table` and
`dbms_scheduler.create_job`.

`Destructive: yes` means the script removes data or objects that a later run cannot recreate from
the repository. ai-live-hub's `db/library/framework/demo/00_clean.sql` is an example.

In `Expected objects`, `TYPE` is a `USER_OBJECTS.OBJECT_TYPE` value such as `TABLE`, `VIEW`,
`PACKAGE` or `PACKAGE BODY`. `NAME` is in upper case and has no schema prefix. A name may use a
substitution variable (Section 7).

### 5.3 Rules

- Each field appears at most once. Field names are matched exactly, including case.
- An unknown field name fails validation. This catches misspellings.
- No header line may end in `-` (Section 3, item 10).
- Values are trimmed of leading and trailing spaces.

### 5.4 Why prompts

- The log shows each leaf's intent at the point where the leaf starts. In a tree run, this gives
  the order of the work and the reason for each step.
- The runner no longer copies the header into the log, so the log holds it once.
- A script run in SQLcl without the runner still prints its intent.

---

## 6. Checks before connecting

The runner reads the header from the script file before it starts SQLcl. In a tree run it reads
the header of every script in the tree (Section 9.1). If any check fails, the runner connects to
no database. It prints the reason and exits with the code in Section 12.2.

### 6.1 Header validation

The runner checks every header against Section 5. A missing header, a missing required field, an
unknown field, a bad value or a line ending in `-` fails the check. The message names the file,
the line number and the problem.

### 6.2 Label check

For a script marked `Changes objects: no`, the runner removes comments and searches the rest for
these words, ignoring case: `create`, `alter`, `drop`, `rename`, `truncate`, `grant`, `revoke`,
`comment on`, `execute immediate`, `compile`, `create_external_table`, `create_job`. Any match
fails the check. The message names the word and the line.

Each word matches only as a whole word. A word boundary is any character other than a letter, a
digit, `_`, `$` or `#`, or the start or end of a line. So `created_at` and `drop_count` do not
match, and `dbms_scheduler.create_job` does. In `comment on` and `execute immediate`, the two words
may be separated by any run of spaces, tabs or line breaks.

A word inside a string literal also matches. The fix is to mark the script `Changes objects: yes`.
This costs nothing at run time, because the compile check runs after every step whatever the
label (Section 10.1).

### 6.3 Runs on

The runner refuses a run whose `--env` is not listed in `Runs on`. In a tree run, the run is
allowed only on environments that every script in the tree lists. `all` lists every environment.

### 6.4 Destructive

A run that includes a script marked `Destructive: yes` needs the flag `--confirm-destructive`. On
`prod` it also needs `ALLOW_PROD_SQL=yes`, as today. The log records that the flag was given.

### 6.5 Substitution variables

The runner lists every substitution variable used in the tree, in the form `<char><name>.` with the
character from Section 7.3. Each must be defined in the environment's configuration file
(Section 7), or be one the runner defines itself (Section 8). An undefined variable fails the check
(Section 3, item 9). Positional parameters such as `<char>1` are allowed only in the step script.

---

## 7. Configuration and substitution variables

### 7.1 Configuration files

Each environment has a configuration file `config/defines/<env>.sql` that holds only `define`
commands:

```sql
define app_schema = ROAD_TRACKER
define tenancy_schema = ROAD_TRACKER_TENANCY
define ords_alias = road-tracker
```

These files hold names and settings, and are tracked in git. Credentials stay in SQLcl saved
connections.

### 7.2 Use in scripts

Scripts refer to a value as `<char>name.`. For example, with `¬` as the character:

```sql
grant select on ¬app_schema..items to ¬tenancy_schema.;
```

The full stop ends the variable name. A second full stop is needed before a `.` that follows it.

### 7.3 Substitution character

The runner starts each session with `set define <char>` in place of `set define off`. The
character must appear in no tracked SQL file of any consumer repository. On 14 December 2026:

| Character | ai-live-hub SQL files containing it | road-kit, road-tracker, road-cal and road-planner SQL files containing it |
|---|---|---|
| `^` | 104 | 5 |
| `~` | 153 | 9 |
| `#` | 58 | 3 |
| `` ` `` | 4 | 10 |
| `§` | 0 | 1 |
| `¬` | 0 | 0 |

`^` is ruled out because it appears in regular expressions. The proposed character is `¬`. It needs
a spike to confirm that SQLcl accepts it under `set define` and reads it correctly from UTF-8 files
(Section 17.1, question 1). The runner's lint (Section 15.1) fails any script that uses the
character outside a substitution variable.

### 7.4 Secrets

A configuration file must not define a password, key or token. The runner sets `set verify on`, so
SQLcl prints each line before and after substitution, and that output goes into the log. The lint
fails any `define` whose name contains `password`, `secret`, `key` or `token`.

---

## 8. The session

For every run, the runner writes this session to `session.sql` in the run's temporary folder, in
UTF-8, and starts SQLcl as `sql -name <connection> @<temporary folder>/session.sql </dev/null`,
with the project root as its working directory. The session is not sent on stdin: SQLcl 26.3
decodes stdin as Latin-1, so `set define ¬` arrives as `set define Â¬` and fails, while files run
with `@` are read as UTF-8 (Section 17.1, question 1). SQLcl is not started with `-S`: under `-S`
SQLcl 26.3.2 prints nothing for `set echo on`, and the log would lose the statements that v1 logs
record.

The session:

```sql
whenever oserror exit failure rollback
whenever sqlerror exit failure rollback
set feedback on
set timing on
set serveroutput on size unlimited
set define ¬
set verify on
set sqlblanklines on
<set echo on | set echo off>                -- from --log-level, as today
alter session disable parallel dml;
@config/defines/<env>.sql
define step = <runner>/sql/step.sql
define run_mode = <leaf | tree | from-empty>
@<runner>/sql/run_begin.sql
@¬step. <script path relative to the project root>
@<runner>/sql/run_end.sql
exit success
```

- `alter session disable parallel dml` is sent before any script, in every run. It is built ahead of
  the rest of v2 (Section 19). Parallel DML caused ORA-12801 and ORA-12860 in the run history. A
  script that needs parallel DML enables it itself and disables it again before it ends.
- `step.sql`, `run_begin.sql` and `run_end.sql` are part of the runner and are installed with it.
- `run_begin.sql` sets up the bind variables that the step script uses.
- In `from-empty` mode (Section 10.4), `run_begin.sql` fails the run if the schema holds any object.
- `run_end.sql` runs the expected-objects check (Section 11) and prints `[RUN] END`.
- The current `USER_ERRORS_CHECK` query is removed. The compile check (Section 10) replaces it.

---

## 9. Steps and script trees

### 9.1 Reading the tree

Before connecting, the runner follows every `@¬step. <path>` call from the script it was given,
reading each called file in turn. It builds the list of scripts in the tree and applies Section 6
to all of them.

- Paths in step calls are relative to the project root and written out in full. A path built from a
  substitution variable fails the check, because the runner cannot follow it before the run.
- A script called twice is read once. A loop of calls fails the check.
- A phase or root script that calls a child with `@` or `@@` instead of `@¬step.` fails the check.
  Every child must run as a step so that it is timed and checked.

### 9.2 The step script

Phase and root scripts call each child with:

```sql
@¬step. deploy/create/10_tables/items.sql
```

`sql/step.sql` takes the path as its first parameter and does this, in order:

1. Works out the nesting depth and saves it, with the child's path, in variables for this depth.
   The path must be saved because a nested step call overwrites the positional parameter `¬1`, so
   the END line would otherwise print the path of the last nested child.
2. Reads `systimestamp` into a bind variable for this depth and prints the BEGIN line (Section 9.4).
3. Saves the list of invalid objects into a bind variable for this depth (Section 10.2, step 1).
   This is done in the same PL/SQL block as step 2, so it adds no round trip.
4. Runs the child with `@<path>`.
5. Runs the compile check (Section 10.2, steps 2 to 5), in the same PL/SQL block as step 6.
6. Reads `systimestamp` again and prints the END line, with the elapsed time and the check result.

The step script creates no object in the schema. It keeps its state in bind variables and
substitution variables.

If the child fails, `whenever sqlerror` ends the session at the failing statement. No END line is
printed for the failed step or for the phase steps that contain it. The runner reports the step
with the latest BEGIN line and no END line as the failed step.

### 9.3 Session state

All steps of a tree run share one session. A leaf therefore must leave no state behind:

- No `connect`.
- No `alter session set current_schema`.
- Any `set` command that a leaf changes is set back before the leaf ends. `set define`,
  `whenever` and `set serveroutput` are not changed at all.

A leaf that breaks these rules may pass when run alone and fail, or pass wrongly, in a tree run.
The lint (Section 15.1) fails any leaf that contains `connect`, `current_schema`, `set define` or
`whenever`.

### 9.4 Timing

Every step prints two lines into the log:

```
[STEP] BEGIN deploy/create/10_tables/items.sql 2026-12-14T23:10:02.114Z depth=2
[STEP] END deploy/create/10_tables/items.sql 2026-12-14T23:10:03.402Z depth=2 elapsed=1.288s new_invalid=0
```

- Times are `systimestamp at time zone 'UTC'`, to the millisecond.
- `elapsed` is the END time minus the BEGIN time of the same step.
- Each time is read with a query. That is one round trip per BEGIN and per END, expected to take
  tens of milliseconds on ADB.
- A phase step's elapsed time includes its children.
- `new_invalid` is `skipped` when the compile check did not apply.
- Each line ends with `run=<run id>`, and so does `[RUN] END`. The runner and the history read only
  lines that carry the run's own id, so a line a script prints cannot pass for a step line.
- BEGIN is printed before the child's intent header, so the header lines sit inside the step.

SQLcl's `set timing on` still prints the time of each statement, so the log shows the slow
statement inside a slow step.

---

## 10. The compile check

### 10.1 When it runs

After every step, in leaf runs and tree runs alike, whatever the script's label. The step script
does not read headers. In most steps the check is one query that takes under 1 ms (Section 10.2),
so there is nothing to gain by skipping it.

### 10.2 What it does

1. Before the step, it saves the list of objects in `USER_OBJECTS` with `STATUS = 'INVALID'`.
2. After the step, it reads the list again, and removes the objects that were in the first list.
3. If nothing is left, the step passes and `new_invalid=0`. No compile is run.
4. If any are left, it runs `dbms_utility.compile_schema(schema => user, compile_all => false)`,
   which recompiles only invalid objects. Then it reads the list again, and again removes the
   objects that were in the first list.
5. If any are still left, it prints each one with its rows from `USER_ERRORS`, then raises
   `ORA-20990: new invalid objects after <path>`. `whenever sqlerror` ends the session.

**Why reading the list first misses nothing.** Oracle marks an object `INVALID` as soon as it is
broken, without being compiled. A script can leave a new invalid object in two ways, and both show
in the first read:

- An object the script creates or replaces fails to compile, such as a package body with an error.
  Oracle stores it as `INVALID` at once.
- A DDL change invalidates the objects that depend on it (Section 3, item 4). They show `INVALID`
  until something compiles them.

The compile in step 4 is needed only to tell the second case apart from a real error: a dependent
object that recompiles cleanly does not fail the step. So it runs only when step 2 finds something.

**Cost.** Measured on 15 December 2026 (Section 17.1, question 2), reading the list took under 1 ms
and `compile_schema` took about 0.8 seconds even with nothing to compile. Most steps leave nothing
invalid, so most steps never compile. In a build from empty, tables come before the code that uses
them, so table DDL has no dependents to invalidate. Compiles happen mainly in upgrades, about once
per table change.

**The schema is changed less.** The check compiles only when the step left something new. An object
left invalid by an earlier run is not recompiled by every later step.

An object that was invalid before the step and is still invalid after it does not fail the step.
It is listed in the log as `[CHECK] still invalid: <type> <name>`, so it stays visible.

### 10.3 Lists in bind variables

The lists are built with `json_arrayagg(... returning clob)`, so a schema with many invalid objects
does not reach a length limit.

### 10.4 From-empty runs

`--from-empty` sets `run_mode` to `from-empty`. It is meant for the root script.

- `run_begin.sql` fails the run if the schema holds any object, before any step runs.
- At the end, `run_end.sql` fails the run if any object in the schema is invalid. Nothing existed
  before the run, so every invalid object is this run's.

---

## 11. The expected-objects check

`run_end.sql` checks every `Expected objects` entry from every script that ran, after the last step.
Before connecting, the runner writes the entries from the headers it read into a generated script in
the run's temporary folder, and `run_end.sql` calls it. A substitution variable is not used, because
its value may be too short for a long list.

For each entry, the object must exist in `USER_OBJECTS` with `STATUS = 'VALID'`. A missing or
invalid object is printed as `[CHECK] expected object missing: <type> <name> (from <path>)` or
`[CHECK] expected object invalid: ...`. Any such line fails the run with `ORA-20991`.

Entries from scripts that did not run, because the session ended earlier, are not checked.

---

## 12. Outcome and exit codes

### 12.1 Outcome

A run is FAILURE if any of these is true:

- SQLcl exits with a code other than 0.
- The log has a line that starts with `ORA-`, `PLS-` or `SP2-`, or with `Unknown connection`.
  This is the v1 rule.
- The log has a line that starts with `SQL Error: ORA-`, `SQL Error: PLS-` or `SQL Error: SP2-`,
  which is how SQLcl reports an error in a SQL statement.
- The log has a line that starts with `Unknown Command`. SQLcl reports a line it cannot parse this
  way, does not act on `whenever sqlerror`, and carries on, so v1 logged such runs as SUCCESS.
- The log has no `[RUN] END` line.

Otherwise the run is SUCCESS.

On FAILURE the runner prints these lines to the console:

```
[ERROR] FAILURE
[ERROR] failed step: deploy/create/70_package_bodies/item_api.sql
[ERROR] first error: ORA-20990: new invalid objects after deploy/create/70_package_bodies/item_api.sql
[ERROR] log: logs/dev/runs/20261214_231002_00_full_4242.log
```

`failed step` is left out of a leaf run. This covers atlas ledger entry B-06.

### 12.2 Exit codes

| Code | Meaning |
|---|---|
| 0 | SUCCESS |
| 1 | FAILURE during the run |
| 2 | Bad arguments or configuration |
| 3 | Header validation or label check failed (Sections 6.1 and 6.2) |
| 4 | Environment not allowed by `Runs on` (Section 6.3) |
| 5 | Destructive run without the needed flags (Section 6.4) |
| 6 | Undefined substitution variable, or a tree that cannot be read (Sections 6.5 and 9.1) |

Codes 2 to 6 mean the runner did not connect.

---

## 13. Log format

The log keeps today's `[INFO]` lines at the top, and its `[OUTCOME]` section at the end. Between
them, SQLcl's output now includes the configuration, the steps and the checks. An extract from a
tree run:

```
[INFO] RUN_ID=20261214_231002_00_full_4242
[INFO] ENV=dev
[INFO] SCRIPT=deploy/create/00_full.sql
[INFO] RUN_MODE=tree
[INFO] TREE_SCRIPTS=14
[INFO] CONFIRM_DESTRUCTIVE=no
...
[STEP] BEGIN deploy/create/00_full.sql 2026-12-14T23:10:01.902Z depth=1
[INTENT] Purpose: Build road-tracker's schema from empty.
...
[STEP] BEGIN deploy/create/10_tables/items.sql 2026-12-14T23:10:02.114Z depth=2
[INTENT] Purpose: Create the items table.
[INTENT] Runs on: all
[INTENT] Changes objects: yes
[INTENT] Destructive: no
[INTENT] Expected objects: TABLE ITEMS
Table ITEMS created.
Elapsed: 00:00:00.212
[STEP] END deploy/create/10_tables/items.sql 2026-12-14T23:10:03.402Z depth=2 elapsed=1.288s new_invalid=0
...
[CHECK] expected objects: 31 of 31
[RUN] END 2026-12-14T23:10:41.077Z
[OUTCOME]
STATUS=SUCCESS
SQLCL_EXIT=0
```

Anything that reads the log takes only lines that start with `[INTENT] `, `[STEP] `, `[CHECK] ` or
`[RUN] `. With `set echo on`, SQLcl also prints each command, such as `prompt [INTENT] ...`. Those
lines start with the command, so the parser skips them.

---

## 14. Run history

### 14.1 Source

`bin/db-history-init.sh` rebuilds the history from the logs, as today. Intent values come from the
`[INTENT]` lines in the log, so the history records the scripts that actually ran. If a tree run
stops at its fourth step, the later steps do not appear.

### 14.2 Changes to the `runs` table

New columns: `run_mode`, `failed_step`, `first_error`, `confirm_destructive`, `ended_at`,
`elapsed_s`. The `intent` column holds the root script's `Purpose`.

### 14.3 New `steps` table

| Column | Content |
|---|---|
| `run_id` | The run, from `runs` |
| `seq` | Order of the step in the run |
| `depth` | Nesting depth |
| `script` | Path relative to the project root |
| `purpose`, `runs_on`, `changes_objects`, `destructive`, `expected_objects` | From the step's `[INTENT]` lines |
| `began_at`, `ended_at`, `elapsed_s` | From the `[STEP]` lines. `ended_at` is empty for a failed step. |
| `new_invalid` | Count, or empty when skipped |
| `status` | `ok`, `failed` or `not run` |

### 14.4 New search commands

- `bin/db-history-steps.sh <run_id>` lists the steps of a run with their times.
- `bin/db-history-slow.sh <env> [n]` lists the slowest steps, and how each one's latest time
  compares with its median over earlier runs.

---

## 15. Moving existing scripts

### 15.1 `bin/intent-lint.sh`

`bin/intent-lint.sh <path>...` applies Sections 6.1, 6.2, 6.5, 7.3, 7.4 and 9.3 to files without
connecting. It reports each problem with the file and line, and exits with code 3 if it finds any.
`make test` in each consumer repository can call it.

### 15.2 `bin/intent-convert.sh`

`bin/intent-convert.sh <file>...` replaces an old comment INTENT block with the new header:

- `Purpose` comes from the old Purpose line, cut to one line.
- `Runs on: all`, `Changes objects: yes` and `Destructive: no` are written as defaults.
- `Expected objects` comes from the old Expected objects lines when they can be read as type and
  name pairs. Otherwise the field is left out.
- Approach, Reason, Risk and Prior history checked are dropped.
- A file that contains `drop`, `truncate` or `delete` is listed for a person to judge whether it is
  destructive.
- A file whose old Risk line names a reset or a removal of data is listed in the same way.

The converter changes no SQL outside the header. Calls to children with `@@` are changed to
`@¬step.` with a path from the project root.

### 15.3 Timetable for each repository

`config/runner.conf` holds `INTENT_MODE=warn` or `INTENT_MODE=require`.

- **warn:** Section 6 failures print warnings and the run goes ahead. A script with no header runs
  as `Runs on: all`, `Changes objects: yes`, `Destructive: no`.
- **require:** Section 6 failures stop the run.

Each repository starts on `warn`. It moves to `require` once `bin/intent-lint.sh` reports nothing.

---

## 16. Tests

`make test` stays offline, using the stub SQLcl in `test/`. New tests:

- Header validation: each rule in Section 5.3, each field in Section 5.2, and a line ending in `-`.
- The label check, including a match inside a string literal.
- `Runs on` for a leaf and for a tree whose scripts list different environments.
- `--confirm-destructive`, alone and with `prod`.
- An undefined substitution variable.
- Tree reading: a full path, a variable path, a child called with `@@`, a repeated script and a loop.
- Log parsing: echo on and echo off give the same steps, a failed step has no END line, and the
  failed step is named.
- History rebuild from fixture logs of a leaf run, a tree run and a failed tree run.
- The console lines and exit code for each failure in Section 12.

Tests against a database run in a dev schema of the sql-runner repository's own choosing:

- A leaf that leaves an invalid package body fails with `ORA-20990`.
- An object that was invalid before the step does not fail it.
- A table change that invalidates a dependent package fails the step.
- `--from-empty` fails on a schema that holds an object.
- A missing expected object fails the run with `ORA-20991`.
- A tree of three leaves gives BEGIN and END lines with times in order.

---

## 17. Open questions and related changes

### 17.1 Open questions

1. **Substitution character.** Answered on 15 December 2026, offline with SQLcl 26.3.2 under
   `/nolog`. SQLcl accepts `¬` under `set define` and reads it correctly from UTF-8 files run with
   `@`, including `¬name..` before a dot, the positional `¬1.` and a nested `@¬step. <path>`. It
   fails on stdin, which SQLcl decodes as Latin-1 whatever `LANG`, `LC_ALL`, `file.encoding` or
   `stdin.encoding` is set to. So the runner writes the session to a file (Section 8).
2. **Cost of `compile_schema`.** How long does `dbms_utility.compile_schema(user, false)` take on
   ai-live-hub's largest demo schema when nothing is invalid? If it takes more than 1 second, the
   tree-run check could read headers after all, and skip leaves marked `Changes objects: no`.
   Partly answered on 15 December 2026, on `ROAD_KIT_DEV` (quoratedb, 146 objects, none invalid),
   not on ai-live-hub's largest schema. `compile_schema(user, false)` took 1.86 seconds on the
   first call and 0.79 seconds on each of the next two. The invalid-object list query of
   Section 10.3 took under 1 ms after the first call. At 0.79 seconds a step, a tree of 400 steps
   would spend about 5 minutes compiling nothing.
   Decided by Simon on 15 December 2026: the check reads the invalid list first, and calls
   `compile_schema` only when the list holds a new object (Section 10.2). So the check costs under
   1 ms in most steps, and the idea of skipping leaves marked `Changes objects: no` is dropped. The
   cost on ai-live-hub's largest schema matters less now, because it is paid only when a step
   leaves something invalid.
3. **Client-side timing.** Does SQLcl support `timing start <name>` and `timing stop`? If so, the
   step script could print a client-side elapsed time next to the database one. The difference
   would show network time.
4. **Running phase scripts outside the runner.** In plain SQLcl, `¬step.` is undefined. Should the
   runner ship a `sql/plain_session.sql` that defines it and the configuration, for use in SQLcl or
   SQL Developer?
5. **Scripts that run in many schemas.** Section 9.3 forbids `connect` in a tree run, so a tree
   runs as one schema. Some scripts do the same small task in many schemas. ai-live-hub's
   `bin/build/set-credentials.sh` creates one credential in each schema through the proxy user, and
   starts a new SQLcl session for each one, at about 20 seconds each on a far database. Two
   possible approaches:
   - A multi-schema run: one SQLcl process that runs `connect -name <conn>` for each schema in a
     list and runs the same leaf after each. This saves the process start but not the connection.
     The runner would own the `connect`, so leaves still contain none.
   - One privileged session that acts on every schema. This is faster, but it uses ADMIN or a
     similar account where the build otherwise works as each schema. It also needs checking that
     the task can be done for another schema (for example, a schema-qualified credential name).
6. **ai-live-hub's copy.** Its `bin/run-sql.sh` differs from upstream by 51 lines. Its changes need
   reviewing before v2 replaces it.
7. **SQLcl's setup calls in each new session.** About 40 of the 57 round trips in one connect and
   exit are calls SQLcl makes before the first statement (Section 3, item 5). Can a SQLcl setting,
   startup option or `login.sql` choice skip them? If so, each connection on a far database would
   drop from about 19 seconds to about 6, with or without v2. This is measured against a far
   database, where the round trip is 150 ms or more.
   Partly answered on 15 December 2026 against quoratedb in uk-cardiff-1, where the TCP round trip
   from the Mac is about 18 ms. A connect, one select and exit took about 3.0 seconds, against
   0.68 seconds for SQLcl started with `/nolog`. `-noupdates` and `-nohistory` made no difference.
   `sql -help` lists no option that skips the setup calls. The schema cannot read `v$statname`, so
   the calls were not counted here. On a near database the setup calls cost about 1 second at most
   (57 round trips at 18 ms), and most of the 3 seconds is client time. Whether `login.sql` or a
   `set ddl` setting removes the calls still needs a far database and a packet capture.

### 17.2 Related changes, decided separately

These came out of the same review and are not part of this specification. Parallel DML off was on
this list in version 0.1. It was agreed on 13 December and is now in Section 8.

- A read mode for ad-hoc queries, for example `run-sql.sh --env dev --query "select ..."`, logged
  like any other run. 25% of agent SQL calls bypass the runner today, almost all of them reads.
- Install the runner once on the PATH. Each repository would keep only its configuration and
  `logs/`. Today each repository holds a copy, and copies drift.
- Stop recording `GIT_COMMIT` and `GIT_DIRTY`, or record a hash of the diff instead. 95% of runs
  record a dirty working tree.

---

## 18. Consumers

Installed copies of the runner are in road-kit, road-cal, road-blogger, quorate, road-tracker,
road-planner, road-beacon, road-ks, select-ai, data-engines and ai-live-hub. Each moves to v2 by
reinstalling, then following Section 15.3. ai-live-hub's copy is reviewed first (Section 17.1,
question 6).

aida is the twelfth consumer, but it has no installed copy. It runs a stale fork of an older runner
in its own `bin/` (atlas ledger L-02). It moves to v2 only when that fork is replaced by an installed
copy. An atlas ledger entry should track the rollout, so
each repository's progress is checkable.

---

## 19. Build order

Agreed in the build-evidence action plan of 15 December 2026. Tree runs come before the intent
header because they save the most time on a far database (Section 3, item 5). Tree runs depend on
parts of other sections, so each phase below names what it takes from them.

1. **Phase 1. Parallel DML off and the spikes.** The `alter session disable parallel dml` line in
   Section 8, with an offline test that the session sends it. The spikes for Section 17.1,
   questions 1, 2, 5 and 7.
2. **Phase 2. Tree runs and per-step timing.** Sections 9 and 9.4, with what they need:
   - Section 7 and the session of Section 8, so that `¬step.` and the configuration files work;
   - the tree reader of Section 9.1 and the substitution-variable check of Section 6.5, without
     the header checks of Sections 6.1 to 6.4;
   - the failed-step and first-error lines of Section 12.1, which close B-06;
   - the `steps` table of Section 14.3, filled from `[STEP]` lines, with the intent columns empty.
   The compile check is not built yet, so every END line shows `new_invalid=skipped`, and the
   current USER_ERRORS query stays until phase 3 replaces it.
3. **Phase 3. The rest.** The intent header (Section 5), the checks before connecting (Sections 6.1
   to 6.4), the compile check (Section 10), the expected-objects check (Section 11), the remaining
   log and history changes (Sections 13 and 14), and the tools of Section 15.
