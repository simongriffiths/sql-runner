-- Example tree run: this root script calls three leaves as steps, in one SQLcl session.
-- Run it with: bin/run-sql.sh --env dev --script examples/tree/00_root.sql
-- It only selects from DUAL and creates no object.

define example_name = sql_runner_tree_example

@¬step. examples/tree/10_a.sql
@¬step. examples/tree/20_b.sql
@¬step. examples/tree/30_c.sql
