# HANDOFF

Current state of the run-sql v2 build. Spec: `spec/run-sql-v2-spec-v1.md`, build order in Section 19.
Branch: `run-sql-v2`. Nothing is pushed.

## Phase 1: parallel DML off and the spikes (approved by Simon, 15 December 2026)

| Item | State | Result |
|---|---|---|
| Spec gaps from the review | done, `b9d8d69` | Version 0.2. Adds the build order (Section 19), puts parallel DML off in the Section 8 session, makes the label check match whole words, saves the step path for each depth, adds question 7, and notes that aida runs a fork. |
| Parallel DML off | done, `40c17cc` | `bin/run-sql.sh` sends `alter session disable parallel dml;` before the script at both log levels. An offline test checks that it comes before the `@` line, and the test was seen to fail when the line was removed. Done by a coding subagent and checked here. |
| Spike 1: `¬` as substitution character | done, offline | Works from UTF-8 files run with `@`, including `¬1.` and a nested `@¬step.`. Fails on stdin, which SQLcl 26.3.2 decodes as Latin-1 whatever the locale or Java encoding settings. So v2 writes the session to a file (spec Section 8). Also found: an undefined variable in a file-fed session prints `Substitution cancelled` and exits 0, so the `[RUN] END` check is needed. |
| Spike 2: cost of `compile_schema` | partly done | On `road_kit_dev` (schema `ROAD_KIT_DEV` on quoratedb, 146 objects, none invalid): 1.86 s on the first call, then 0.79 s. The invalid-list query takes under 1 ms. Run log `logs/dev/runs/20261215_185830_compile-schema-cost_74978.log`. It changed nothing, because no object was invalid. ai-live-hub's largest schema is not measured. |
| Spike 3: SQLcl setup calls (question 7) | partly done | On quoratedb (18 ms round trip), a session costs about 3.0 s, against 0.68 s for SQLcl with `/nolog`. `-noupdates` and `-nohistory` save nothing. The setup calls were not counted, because the schema cannot read `v$statname`. `login.sql` and `set ddl` still need a far database and a packet capture. |
| Question 5: scripts that run in many schemas | waiting | A design choice. Needs far-database numbers. |

The sql-runner repo now has a local, untracked `config/connections.conf` with `dev = road_kit_dev`.

## Phase 2: tree runs and per-step timing (started by Simon, 15 December 2026)

Built, reviewed and checked on dev. Rulings and departures from the spec are in DECISIONS.md.

| Item | State | Result |
|---|---|---|
| Session in a UTF-8 file, `set define ¬`, step scripts in `bin/sql-runner/`, tree reader, console lines (B-06) | done, `07572b1` | Coding subagent, checked here. |
| `steps` table and `bin/db-history-steps.sh` | done, `21fa379` | Coding subagent, checked here. |
| Fixes from a read-only review | done, `5697456`, `43c300f` | Unknown Command and `SQL Error: ORA-` lines now fail a run. Unknown Command runs were logged SUCCESS in v1, which is older than v2 and now fixed. SQLcl runs without `-S` again, so logs keep the statements. Step lines carry `run=<id>`. Tighter tree-reader rules. Two installer fixes. The rebuild and the runner now share one list of error lines. |
| Spec and DECISIONS.md brought in line | done, `b9d8d69`…`7c0c037` | |
| Dev check | done | `examples/tree/00_root.sql` on road_kit_dev, three runs, normal and debug: all SUCCESS, with steps in order in the log and in history. |

**Measured on quoratedb.** A step costs about 1.3 to 1.5 s in all: 0.55 to 0.77 s inside the step, and about 0.8 s between steps. The spec expected tens of milliseconds. A new session costs about 3 s, so tree runs save about half here. Phase 3 should find where the step overhead goes, before the compile check adds to it. It looks like SQLcl client time around each `@` and each PL/SQL block. Run-to-run variation is large: the root took between 4.6 and 8.3 s.

**Not done in phase 2:**
- `Unsupported Command`, `IO Error` and `Invalid SET syntax` are not in the FAILURE rule.
- Step paths with spaces do not work, as in v1.
- The installer does not update a consumer's own `skills/sql-runner/` copy.
- The atlas ledger entry B-06 still says sql-runner is a `candidate`. The runner now prints the first error and the log, and the ledger lives in road-atlas.
- During the build, a subagent deleted four of its own early dev run logs from the untracked `logs/` folder. The logs are the source of truth, so this should not happen again. Future briefs say so.

## Pending decisions

- Whether the compile check reads the invalid list first and calls `compile_schema` only when it holds a new object (spec 17.1, question 2). This saves about 0.8 s a step, or about 5 minutes over 400 steps.
- Whether to measure spike 2 on ai-live-hub's largest schema and spike 3 on a far database (adbdemo) before phase 3.
- Whether to push `run-sql-v2`. Nothing is pushed.
