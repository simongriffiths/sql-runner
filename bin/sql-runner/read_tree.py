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
"""

import argparse
import os
import re
import sys

DEFINE_CHAR = "¬"  # ¬
NAME = r"[A-Za-z0-9_$#]+"
WORD_CHARS = "A-Za-z0-9_$#"

# Names SQLcl defines in every session.
PREDEFINED = {
    "_connect_identifier", "_date", "_editor", "_o_release", "_o_version", "_privilege",
    "_sqlplus_release", "_user", "_sql_id", "_pwd", "_rc", "_sqlcl_release",
}

STEP_CALL = re.compile(
    r"^\s*(?:@@?|start\s+)\s*" + DEFINE_CHAR + r"step\b\.?(.*)$", re.IGNORECASE
)
# `start with` begins a hierarchical query clause, not a script call.
CHILD_CALL = re.compile(r"^\s*(@@|@|start\s+(?!with\b))\s*(\S+)", re.IGNORECASE)
VAR_REF = re.compile(DEFINE_CHAR + DEFINE_CHAR + r"?(" + NAME + r")")
DEFINE_STMT = re.compile(r"^\s*def(?:i(?:n(?:e)?)?)?\s+(" + NAME + r")\s*=", re.IGNORECASE)
COLUMN_STMT = re.compile(r"^\s*col(?:u(?:m(?:n)?)?)?\s", re.IGNORECASE)
NEW_VALUE = re.compile(r"(?<![" + WORD_CHARS + r"])(?:new|old)_v[a-z]*\s+(" + NAME + r")",
                       re.IGNORECASE)
REMARK_LINE = re.compile(r"^\s*(?:--|rem(?:a(?:r(?:k)?)?)?(?:\s|$))", re.IGNORECASE)

# Section 9.3: words a leaf in a tree run should not contain. `connect by` is a query clause.
LEAF_WORDS = [
    ("connect", re.compile(r"(?<![" + WORD_CHARS + r"])connect(?![" + WORD_CHARS + r"])(?!\s+by\b)",
                           re.IGNORECASE)),
    ("current_schema", re.compile(r"(?<![" + WORD_CHARS + r"])current_schema(?![" + WORD_CHARS + r"])",
                                  re.IGNORECASE)),
    ("set define", re.compile(r"(?<![" + WORD_CHARS + r"])set\s+define(?![" + WORD_CHARS + r"])",
                              re.IGNORECASE)),
    ("set serveroutput off", re.compile(r"(?<![" + WORD_CHARS + r"])set\s+serveroutput\s+off(?![" + WORD_CHARS + r"])",
                                        re.IGNORECASE)),
    ("whenever", re.compile(r"(?<![" + WORD_CHARS + r"])whenever(?![" + WORD_CHARS + r"])",
                            re.IGNORECASE)),
]


class Tree:
    def __init__(self, root):
        self.root = root
        self.read = {}  # real path -> display path
        self.children = {}  # real path -> number of children
        self.refs = []  # (display, line number, name)
        self.defined = set()
        self.warnings = []
        self.errors = []
        self.code_lines = {}  # real path -> [(line number, code without comments)]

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


def strip_comments(line, in_block):
    """Remove /* */ and -- comments. Returns (code, still inside a block comment)."""
    out = []
    i = 0
    while i < len(line):
        if in_block:
            end = line.find("*/", i)
            if end < 0:
                return "".join(out), True
            i = end + 2
            in_block = False
        elif line.startswith("/*", i):
            in_block = True
            i += 2
        elif line.startswith("--", i):
            break
        else:
            out.append(line[i])
            i += 1
    return "".join(out), in_block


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
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            lines = handle.read().splitlines()
    except OSError as exc:
        tree.errors.append("%s: cannot read file: %s" % (shown, exc.strerror))
        return

    stack.append(real)
    in_block = False
    code_lines = []
    for number, line in enumerate(lines, start=1):
        code, in_block_after = strip_comments(line, in_block)
        was_in_block = in_block
        in_block = in_block_after
        code_lines.append((number, code))
        where = "%s:%d" % (shown, number)

        if not REMARK_LINE.match(line):
            for match in VAR_REF.finditer(line):
                tree.refs.append((where, match.group(1).lower()))
        match = DEFINE_STMT.match(line)
        if match:
            tree.defined.add(match.group(1).lower())
        if COLUMN_STMT.match(line):
            for match in NEW_VALUE.finditer(line):
                tree.defined.add(match.group(1).lower())

        if was_in_block:
            continue
        step = STEP_CALL.match(line)
        if step:
            tree.children[real] += 1
            raw = clean_path(step.group(1))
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
        call = CHILD_CALL.match(line)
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
    run_mode = "tree"
    try:
        with open(script, encoding="utf-8", errors="replace") as handle:
            run_mode = "tree" if any(STEP_CALL.match(l) for l in handle.read().splitlines()) else "leaf"
    except OSError:
        pass

    seen = set()
    for where, name in tree.refs:
        if name.isdigit():
            if (where, name) not in seen:
                seen.add((where, name))
                tree.warnings.append("%s: positional parameter %s%s is meant only for the step script"
                                     % (where, DEFINE_CHAR, name))
            continue
        if name not in tree.defined and (where, name) not in seen:
            seen.add((where, name))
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
