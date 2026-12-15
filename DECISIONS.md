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
  repeated script and a loop still fail with exit code 6, as Sections 6.5 and 9.1 say.
- **A missing `config/defines/<env>.sql` is skipped** with an `[INFO]` line. Any variable a script
  then uses is undefined, and the check before connecting catches it.
- **`step.sql` re-asserts `set define ¬` and both `whenever` settings after each child,** so a leaf
  that changes them cannot break the END line or later steps.
- **Variables that scripts define themselves count as defined** in the check of Section 6.5. That
  means `define <name> =` and `column ... new_value <name>` anywhere in the tree.
