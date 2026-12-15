"""Read a script tree before the runner connects (run-sql v2 spec, Sections 6.5 and 9.1).

Usage:
    python3 -I bin/sql-runner/read_tree.py --root <project root> --script <script path>
        [--defines <config/defines/env.sql>] [--defined name,name,...]

Follows every `@¬step. <path>` call from the given script, and every `@`, `@@` and `start` child
for reading only. Prints, on stdout:

    RUN_MODE=tree|leaf
    TREE_SCRIPTS=<number of scripts read>
    [WARN] <file>:<line>: <message>      (zero or more)
    [ERROR] <file>:<line>: <message>     (zero or more)

Exits 0 when the tree can be run, 6 when it cannot, and 2 on bad arguments.

Each file is split into SQLcl commands and SQL or PL/SQL statements, the way SQLcl 26.3.2 reads
them. What SQLcl substitutes differs between the two (checked offline):

- Lines starting `--`, `/* ... */` comments at the start of a command, and `rem`, `rema`, `remar`
  and `remark` lines are not substituted.
- Inside a SQL or PL/SQL statement, text after `--` and inside `/* ... */` is not substituted.
  Text inside string literals is.
- In a SQLcl command (prompt, define, set, @, exec and the rest), text after `--` or inside
  `/* ... */` is substituted, so it is checked.
"""

import argparse
import os
import re
import sys

DEFINE_CHAR = "¬"  # ¬
NAME = r"[A-Za-z0-9_$#]+"
WORD_CHARS = "A-Za-z0-9_$#"
NOT_WORD_AFTER = r"(?![" + WORD_CHARS + r"])"

# Names SQLcl defines in every session.
PREDEFINED = {
    "_connect_identifier", "_date", "_editor", "_o_release", "_o_version", "_privilege",
    "_sqlplus_release", "_user", "_sql_id", "_pwd", "_rc", "_sqlcl_release",
}

# Names the runner defines in the session. A script that defines one of them breaks the run.
RESERVED_NAMES = {"step", "run_mode"}
RESERVED_PREFIX = "_sr_"

# `@¬step. path`, `@@¬step. path` or `start ¬step. path`. The rest of the line after `¬step` is
# group 1. SQLcl reads `@¬step.d/b.sql` as one file name, so a space must follow.
STEP_CALL = re.compile(r"^(?:@@?|start\s+)\s*" + DEFINE_CHAR + r"step" + NOT_WORD_AFTER + r"(.*)$",
                       re.IGNORECASE)
# `start with` begins a hierarchical query clause, not a script call.
CHILD_CALL = re.compile(r"^(@@|@|start\s+(?!with\b))\s*(\S+)", re.IGNORECASE)
VAR_REF = re.compile(DEFINE_CHAR + DEFINE_CHAR + r"?(" + NAME + r")")
DEFINE_STMT = re.compile(r"^\s*def(?:i(?:n(?:e)?)?)?\s+(" + NAME + r")\s*=", re.IGNORECASE)
ACCEPT_STMT = re.compile(r"^acc(?:e(?:p(?:t)?)?)?\s+(" + NAME + r")", re.IGNORECASE)
COLUMN_STMT = re.compile(r"^col(?:u(?:m(?:n)?)?)?\s", re.IGNORECASE)
NEW_VALUE = re.compile(r"(?<![" + WORD_CHARS + r"])(?:new|old)_v[a-z]*\s+(" + NAME + r")",
                       re.IGNORECASE)
REMARK_LINE = re.compile(r"^rem(?:a(?:r(?:k)?)?)?(?:\s|$)", re.IGNORECASE)
# EXIT and QUIT have no abbreviations in SQLcl 26.3.2 (`exi` and `qui` are Unknown Command).
EXIT_CMD = re.compile(r"^(exit|quit)" + NOT_WORD_AFTER, re.IGNORECASE)
SET_CMD = re.compile(r"^set\s", re.IGNORECASE)
# SQLcl 26.3.2 accepts serverout, serveroutp, serveroutpu and serveroutput, and rejects shorter
# forms and `of`. A SET command may set several options.
SERVEROUTPUT_OFF = re.compile(r"(?<![" + WORD_CHARS + r"])serverout(?:p(?:u(?:t)?)?)?\s+off"
                              + NOT_WORD_AFTER, re.IGNORECASE)

# First words that begin a SQL statement, which ends with `;` or a `/` line.
SQL_WORDS = {
    "select", "with", "insert", "update", "delete", "merge", "create", "alter", "drop", "grant",
    "revoke", "truncate", "comment", "lock", "rename", "commit", "rollback", "savepoint", "call",
    "explain", "analyze", "audit", "noaudit", "purge", "flashback", "associate", "disassociate",
    "values", "(",
}
# SET commands that are SQL, not SQLcl.
SQL_SET = re.compile(r"^set\s+(transaction|role|constraints?)" + NOT_WORD_AFTER, re.IGNORECASE)
# Statements that end only with a `/` line.
PLSQL_START = re.compile(
    r"^(?:begin|declare)" + NOT_WORD_AFTER + r"|^create\s+(?:or\s+replace\s+)?"
    r"(?:(?:editionable|noneditionable)\s+)?(?:procedure|function|package|trigger|type|library|java)"
    + NOT_WORD_AFTER, re.IGNORECASE)
FIRST_WORD = re.compile(r"^(\(|[A-Za-z_][" + WORD_CHARS + r"]*)")

# Section 9.3: words a leaf in a tree run should not contain. `connect by` is a query clause.
LEAF_WORDS = [
    ("connect", re.compile(r"(?<![" + WORD_CHARS + r"])connect(?![" + WORD_CHARS + r"])(?!\s+by\b)",
                           re.IGNORECASE)),
    ("current_schema", re.compile(r"(?<![" + WORD_CHARS + r"])current_schema(?![" + WORD_CHARS + r"])",
                                  re.IGNORECASE)),
    ("set define", re.compile(r"(?<![" + WORD_CHARS + r"])set\s+define(?![" + WORD_CHARS + r"])",
                              re.IGNORECASE)),
    ("whenever", re.compile(r"(?<![" + WORD_CHARS + r"])whenever(?![" + WORD_CHARS + r"])",
                            re.IGNORECASE)),
]

Q_CLOSE = {"[": "]", "{": "}", "(": ")", "<": ">"}


class Tree:
    def __init__(self, root):
        self.root = root
        self.read = {}  # real path -> display path
        self.children = {}  # real path -> number of children
        self.step_calls = {}  # real path -> number of step calls
        self.refs = []  # (display, line number, name)
        self.defined = set()
        self.warnings = []
        self.errors = []
        self.code_lines = {}  # real path -> [(line number, code without comments)]
        self.step_script = os.path.realpath(os.path.join(root, "bin", "sql-runner", "step.sql"))

    def display(self, path):
        rel = os.path.relpath(path, self.root)
        return path if rel.startswith("..") else rel

    def resolve(self, raw, base_dir):
        path = raw if os.path.isabs(raw) else os.path.join(base_dir, raw)
        path = os.path.normpath(path)
        if not os.path.splitext(path)[1] and not os.path.isfile(path) and os.path.isfile(path + ".sql"):
            path += ".sql"
        return path


def clean_path(text):
    token = text.strip().split()[0] if text.strip() else ""
    token = token.rstrip(";")
    if len(token) >= 2 and token[0] == token[-1] and token[0] in "\"'":
        token = token[1:-1]
    return token


class Lexer:
    """Tracks block comments and string literals across the lines of a SQL or PL/SQL statement."""

    def __init__(self):
        self.in_block = False
        self.quote_end = None  # closing text of the open string or quoted identifier

    def strip(self, line):
        """Returns the line without comments, strings kept, and the code outside strings."""
        code = []
        bare = []
        i = 0
        n = len(line)
        while i < n:
            if self.in_block:
                end = line.find("*/", i)
                if end < 0:
                    return "".join(code), "".join(bare)
                i = end + 2
                self.in_block = False
                code.append(" ")
                bare.append(" ")
            elif self.quote_end is not None:
                end = line.find(self.quote_end, i)
                if end < 0:
                    code.append(line[i:])
                    return "".join(code), "".join(bare)
                code.append(line[i:end + len(self.quote_end)])
                i = end + len(self.quote_end)
                self.quote_end = None
                bare.append(" ")
            elif line.startswith("/*", i):
                self.in_block = True
                i += 2
            elif line.startswith("--", i):
                break
            else:
                ch = line[i]
                prev = line[i - 1] if i > 0 else " "
                q_start = (ch in "qQ" and line.startswith("'", i + 1) and i + 2 < n
                           and not re.match(r"[" + WORD_CHARS + r"]", prev)
                           ) or (ch in "nN" and line[i + 1:i + 3].lower() == "q'" and i + 3 < n)
                if q_start:
                    start = i + 2 if ch in "qQ" else i + 3
                    delim = line[start]
                    self.quote_end = Q_CLOSE.get(delim, delim) + "'"
                    code.append(line[i:start + 1])
                    i = start + 1
                elif ch == "'":
                    self.quote_end = "'"
                    code.append(ch)
                    i += 1
                elif ch == '"':
                    self.quote_end = '"'
                    code.append(ch)
                    i += 1
                else:
                    code.append(ch)
                    bare.append(ch)
                    i += 1
        return "".join(code), "".join(bare)


def statements(lines):
    """Yields (line number, kind, text, starts) for each line.

    kind is "comment" (not substituted), "command" (a SQLcl command line, checked whole), "sql" (a
    line of a SQL or PL/SQL statement, comments removed). starts is the command text when the line
    begins a SQLcl command, after any leading block comment; otherwise None.
    """
    state = None  # None between statements, "sql", "plsql", "command" for a continued command
    lexer = Lexer()
    for number, line in enumerate(lines, start=1):
        if state in ("sql", "plsql"):
            if line.strip() == "/" and not lexer.in_block and lexer.quote_end is None:
                state = None
                yield number, "comment", "", None
                continue
            code, bare = lexer.strip(line)
            if state == "sql" and lexer.quote_end is None and not lexer.in_block \
                    and bare.rstrip().endswith(";"):
                state = None
            yield number, "sql", code, None
            continue
        if state == "command":
            state = "command" if line.rstrip().endswith("-") else None
            yield number, "command", line, None
            continue

        # Between statements: skip leading comments, which SQLcl does not substitute.
        rest = line
        while True:
            if lexer.in_block:
                end = rest.find("*/")
                if end < 0:
                    rest = ""
                    break
                rest = rest[end + 2:]
                lexer.in_block = False
                continue
            stripped = rest.lstrip()
            if stripped.startswith("/*"):
                lexer.in_block = True
                rest = stripped[2:]
                continue
            rest = stripped
            break
        if not rest or rest.startswith("--") or REMARK_LINE.match(rest) or rest.strip() == "/":
            yield number, "comment", "", None
            continue

        match = FIRST_WORD.match(rest)
        word = match.group(1).lower() if match else ""
        if PLSQL_START.match(rest):
            state = "plsql"
        elif word in SQL_WORDS or SQL_SET.match(rest):
            state = "sql"
        if state in ("sql", "plsql"):
            code, bare = lexer.strip(rest)
            if state == "sql" and lexer.quote_end is None and not lexer.in_block \
                    and bare.rstrip().endswith(";"):
                state = None
            yield number, "sql", code, None
            continue
        if rest.rstrip().endswith("-"):
            state = "command"
        yield number, "command", rest, rest.rstrip()


def note_defined(tree, where, name):
    name = name.lower()
    if name in RESERVED_NAMES or name.startswith(RESERVED_PREFIX):
        tree.errors.append("%s: defines %s, a name the runner reserves" % (where, name))
    tree.defined.add(name)


def read_file(tree, path, stack):
    real = os.path.realpath(path)
    shown = tree.display(path)
    if real in stack:
        chain = " -> ".join(tree.read[p] for p in stack[stack.index(real):]) + " -> " + shown
        tree.errors.append("%s: loop of script calls: %s" % (shown, chain))
        return
    if real in tree.read:
        return
    tree.read[real] = shown
    tree.children[real] = 0
    tree.step_calls[real] = 0
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            lines = handle.read().splitlines()
    except OSError as exc:
        tree.errors.append("%s: cannot read file: %s" % (shown, exc.strerror))
        return

    stack.append(real)
    code_lines = []
    for number, kind, text, command in statements(lines):
        where = "%s:%d" % (shown, number)
        code_lines.append((number, text))
        if kind == "comment":
            continue
        for match in VAR_REF.finditer(text):
            tree.refs.append((where, real, match.group(1).lower()))
        if command is None:
            continue

        match = DEFINE_STMT.match(command)
        if match:
            note_defined(tree, where, match.group(1))
        match = ACCEPT_STMT.match(command)
        if match:
            note_defined(tree, where, match.group(1))
        if COLUMN_STMT.match(command):
            for match in NEW_VALUE.finditer(command):
                note_defined(tree, where, match.group(1))
        if EXIT_CMD.match(command):
            tree.warnings.append("%s: '%s' ends the session before the run ends, so the run fails "
                                 "with no [RUN] END line" % (where, EXIT_CMD.match(command).group(1).lower()))
        if SET_CMD.match(command) and SERVEROUTPUT_OFF.search(command):
            tree.warnings.append("%s: 'set serveroutput off' hides the [STEP] lines that follow"
                                 % where)

        step = STEP_CALL.match(command)
        if step:
            tree.children[real] += 1
            tree.step_calls[real] += 1
            after = step.group(1)
            if after.startswith("."):
                after = after[1:]
            if after and not after[0].isspace():
                tree.errors.append("%s: step call needs a space after @%sstep.; SQLcl would read "
                                   "'%sstep.%s' as one file name" % (where, DEFINE_CHAR, DEFINE_CHAR,
                                                                    after.split()[0]))
                continue
            raw = clean_path(after)
            if not raw:
                tree.errors.append("%s: step call has no path" % where)
            elif DEFINE_CHAR in raw:
                tree.errors.append("%s: step path is built from a substitution variable: %s" % (where, raw))
            else:
                child = tree.resolve(raw, tree.root)
                if not os.path.isfile(child):
                    tree.errors.append("%s: step script not found: %s" % (where, raw))
                else:
                    read_file(tree, child, stack)
            continue
        call = CHILD_CALL.match(command)
        if call:
            tree.children[real] += 1
            kind = call.group(1).strip().lower()
            raw = clean_path(call.group(2))
            label = "@@" if kind == "@@" else ("@" if kind == "@" else "start")
            if DEFINE_CHAR in raw:
                tree.warnings.append("%s: child called with %s from a variable path runs untimed and "
                                     "cannot be read before the run: %s" % (where, label, raw))
                continue
            base = os.path.dirname(path) if kind == "@@" else tree.root
            child = tree.resolve(raw, base)
            tree.warnings.append("%s: child called with %s, not @%sstep., runs untimed: %s"
                                 % (where, label, DEFINE_CHAR, raw))
            if not os.path.isfile(child):
                tree.warnings.append("%s: child script not found: %s" % (where, raw))
            else:
                read_file(tree, child, stack)
    stack.pop()
    tree.code_lines[real] = code_lines


def load_defines(path):
    names = set()
    if not path or not os.path.isfile(path):
        return names
    with open(path, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            match = DEFINE_STMT.match(line)
            if match:
                names.add(match.group(1).lower())
    return names


def main():
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--root", required=True)
    parser.add_argument("--script", required=True)
    parser.add_argument("--defines", default="")
    parser.add_argument("--defined", default="")
    try:
        args = parser.parse_args()
    except SystemExit:
        return 2

    root = os.path.normpath(os.path.abspath(args.root))
    script = os.path.normpath(os.path.abspath(args.script))
    tree = Tree(root)
    tree.defined |= PREDEFINED
    tree.defined |= load_defines(args.defines)
    tree.defined |= {n.strip().lower() for n in args.defined.split(",") if n.strip()}

    read_file(tree, script, [])

    root_real = os.path.realpath(script)
    run_mode = "tree" if tree.step_calls.get(root_real, 0) > 0 else "leaf"

    seen = set()
    for where, real, name in tree.refs:
        if (where, name) in seen:
            continue
        seen.add((where, name))
        if name.isdigit():
            if real != tree.step_script:
                tree.errors.append("%s: positional parameter %s%s is meant only for the step script"
                                   % (where, DEFINE_CHAR, name))
            continue
        if name not in tree.defined:
            tree.errors.append("%s: undefined substitution variable %s%s." % (where, DEFINE_CHAR, name))

    if run_mode == "tree":
        for real, shown in tree.read.items():
            if real == root_real or tree.children.get(real, 0) > 0:
                continue
            for number, code in tree.code_lines.get(real, []):
                for word, pattern in LEAF_WORDS:
                    if pattern.search(code):
                        tree.warnings.append("%s:%d: leaf contains '%s', which can change the shared "
                                             "session of a tree run" % (shown, number, word))

    print("RUN_MODE=%s" % run_mode)
    print("TREE_SCRIPTS=%d" % len(tree.read))
    for message in tree.warnings:
        print("[WARN] %s" % message)
    for message in tree.errors:
        print("[ERROR] %s" % message)
    return 6 if tree.errors else 0


if __name__ == "__main__":
    sys.exit(main())
