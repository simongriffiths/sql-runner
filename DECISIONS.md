# DECISIONS

Dated decisions for sql-runner, including where the build differs from `spec/run-sql-v2-spec-v1.md`.

## 15 December 2026

- **Phase 2 started, on the run-sql-v2 branch** (Simon). Spikes 2 and 3 are only partly done. Phase 2
  does not depend on them.
- **The runner's own SQL files live in `bin/sql-runner/`,** in the source repo and in every installed
  copy. The installer copies that folder. The spec's `<runner>/sql/` means this folder.
- **Phase 2 warns where the spec fails, until phase 3 adds `INTENT_MODE`.** A child called with `@`
  or `@@` rather than `@¬step.` gets a warning and runs untimed. So does a leaf in a tree run that
  contains `connect`, `current_schema`, `set define` or `whenever`. Failing these now would stop every
  consumer's existing scripts. A path built from a variable in a step call, an undefined variable, a
  loop and a missing child still fail with exit code 6, as Sections 6.5 and 9.1 say. A script
  reached twice is read once.
- **A missing `config/defines/<env>.sql` is skipped** with an `[INFO]` line. Any variable a script
  then uses is undefined, and the check before connecting catches it.
- **`step.sql` re-asserts `set define ¬` and both `whenever` settings after each child,** so a leaf
  that changes them cannot break the END line or later steps.
- **Variables that scripts define themselves count as defined** in the check of Section 6.5. That
  means `define <name> =` and `column ... new_value <name>` anywhere in the tree.
- **Where the phase 2 build differs from the spec:**
  - `step.sql` does not set `set serveroutput on` again after each child. On quoratedb each one cost
    about 0.25 s, twice a step. `run_end.sql` still sets it, so `[RUN] END` always prints. The tree
    reader warns about any script that turns serveroutput off, in any accepted abbreviation, because
    that would hide the `[STEP]` lines.
  - After each step, `step.sql` sets feedback, timing and verify back to the session defaults, not
    to what a phase script had set.
  - Exit 6 writes no log, like exit 2. The reasons go to the console only.
  - The tree reader is `bin/sql-runner/read_tree.py`, run with `python3 -I`. The runner exits 2 if
    python3 is missing.
  - SQLcl is started without `-S`, as in v1, because `set echo on` prints nothing under `-S` and the
    log would lose the statements. The spec said `-S` in error, and is corrected. Without `-S` the
    log also holds SQLcl's banner, which no parser reads.
  - Step and `[RUN] END` lines end with `run=<run id>` (spec Section 9.4, corrected), so a script
    cannot forge one.
  - Also fail with exit 6: positional parameters outside `step.sql` (as spec 6.5 says), a script that
    defines `step`, `run_mode` or a name starting `_sr_`, and a step call with no space after
    `@¬step.`. Warn: `exit` or `quit` in a tree script, because the run would end before `[RUN] END`.
  - The tree reader ignores comments and `rem` lines only where SQLcl does not substitute in them,
    as tested offline. `accept <name>` counts as defining the name.
- **A run is FAILURE also on `Unknown Command` and `SQL Error: ORA-/PLS-/SP2-` lines** (spec 12.1,
  extended). Unknown Command runs were logged SUCCESS in v1. `Unsupported Command`, `IO Error` and
  `Invalid SET syntax` are not yet in the rule; whether they always mean failure is not known.
- **The compile check reads the invalid list first** (Simon). After each step it compiles only when
  the list holds an object that is new since the step began. Most steps then cost under 1 ms, not
  about 0.8 s. The check runs after every step in leaf and tree runs alike, so it no longer depends
  on the `Changes objects` label. Spec Section 10, version 0.3. Built in phase 3.
