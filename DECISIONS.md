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
    reader warns about a leaf that contains `set serveroutput off`, because that would hide the
    `[STEP]` lines.
  - After each step, `step.sql` sets feedback, timing and verify back to the session defaults, not
    to what a phase script had set.
  - Exit 6 writes no log, like exit 2. The reasons go to the console only.
  - The tree reader is `bin/sql-runner/read_tree.py`, run with `python3 -I`. The runner exits 2 if
    python3 is missing.
  - `set echo on` prints nothing under `sql -S` in SQLcl 26.3.2, so a debug run differs from a normal
    run only by copying output to the console. The echo-on example in spec Section 13 does not occur.
