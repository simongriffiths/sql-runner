# HANDOFF

Current state of the run-sql v2 build. Spec: `spec/run-sql-v2-spec-v1.md`, build order in Section 19.
Branch: `run-sql-v2`. Nothing is pushed.

## Phase 1: parallel DML off and the spikes (approved by Simon, 15 December 2026)

| Item | State | Result |
|---|---|---|
| Spec gaps from the review | done, `b9d8d69` | Version 0.2. Adds the build order (Section 19), puts parallel DML off in the Section 8 session, makes the label check match whole words, saves the step path for each depth, adds question 7, and notes that aida runs a fork. |
| Parallel DML off | done, `40c17cc` | `bin/run-sql.sh` sends `alter session disable parallel dml;` before the script at both log levels. An offline test checks that it comes before the `@` line, and the test was seen to fail when the line was removed. Done by a coding subagent and checked here. |
| Spike 1: `¬` as substitution character | done, offline | Works from UTF-8 files run with `@`, including `¬1.` and a nested `@¬step.`. Fails on stdin, which SQLcl 26.3.2 decodes as Latin-1 whatever the locale or Java encoding settings. So v2 writes the session to a file (spec Section 8). Also found: an undefined variable in a file-fed session prints `Substitution cancelled` and exits 0, so the `[RUN] END` check is needed. |
| Spike 2: cost of `compile_schema` | waiting | Needs a dev connection to ai-live-hub's largest demo schema. |
| Spike 3: SQLcl setup calls (question 7) | waiting | Needs a far database such as adbdemo. `sql -help` lists no option to skip the setup calls. Still to try: `-noupdates`, `-nohistory`, `login.sql` and `set ddl` settings, measured with a packet capture or `v$sesstat`. |
| Question 5: scripts that run in many schemas | waiting | A design choice. It can be settled with spike 3's numbers. |

## Pending decisions

- Which dev database and saved connection the spikes use. The sql-runner repo has no `config/connections.conf` of its own.
