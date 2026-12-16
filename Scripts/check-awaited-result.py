#!/usr/bin/env python3
"""Finds async closures that return a value from both a `do` that awaits and its `catch`.

    python3 -I Scripts/check-awaited-result.py [<file or folder>…]

Swift 6.4.2 (Xcode 27.2) miscompiles that shape at -O when the closure is a task's body (a task
group's child, a `Task`): the `do` path's store into the task's result can be dropped, so the task
hands back memory nobody wrote (swiftlang/swift#92698). It passes every Debug build and `swift
test`, and only crashes a Release build. Such a closure builds its value with `Result.awaiting`
and returns it once (Packages/HermesKit/Sources/HermesKit/Support/AwaitedResult.swift).

Prints `file:line: error: …` for each closure with the shape, and exits 1 if there was any. With no
arguments it scans App, Push, Share and Packages, leaving out build output. Named functions are
left alone: the shape compiles right there. Drop this check once the toolchain fix ships.

Standard library only. It reads Swift as tokens, not as a full parser, so it skips comments,
strings and regex literals and tells a closure's braces from a function's or a statement's by the
tokens in front of them.
"""

import os
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SCAN = ("App", "Push", "Share", "Packages")
SKIP_DIRS = {".build", "build", "DerivedData", "SourcePackages", ".swiftpm"}

IDENT_START = set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_$")
IDENT_CHARS = IDENT_START | set("0123456789")
OPERATOR_CHARS = set("/=-+!*%<>&|^~?")
PUNCT = set("(){}[],;:@\\`")

# Tokens after which a `{` can only open a closure: it stands where an expression goes.
EXPRESSION_BEFORE = {"(", "[", ",", ":", "return", "in", "await", "try", "throw", "{"}
# Operators made of these characters can end a type (`-> Int? {`, `: Set<Int>??`), so they end no
# expression.
TYPE_END_CHARS = set("?!>")
# A `{` straight after one of these opens a function's or an accessor's body.
FUNCTION_BEFORE = {"get", "set", "willSet", "didSet", "_read", "_modify", "init", "deinit",
                   "async", "throws", "rethrows"}
STATEMENT_BEFORE = {"else", "do", "repeat", "defer"}
FUNCTION_KEYWORDS = {"func", "init", "deinit", "subscript"}
STATEMENT_KEYWORDS = {"if", "guard", "while", "for", "switch", "catch", "do", "else", "repeat",
                      "defer"}
TYPE_KEYWORDS = {"struct", "class", "enum", "extension", "protocol", "actor"}
MODIFIERS = {"private", "fileprivate", "internal", "public", "open", "package", "static", "final",
             "override", "mutating", "nonmutating", "nonisolated", "isolated", "lazy", "weak",
             "unowned", "dynamic", "required", "convenience", "optional", "indirect", "async",
             "consuming", "borrowing", "distributed"}
# A line ending in one of these, or the next one starting with one, continues the statement.
CONTINUES_AFTER = {",", "=", "(", "[", "->", ":", "."}
CONTINUES_BEFORE = {".", "->", "where", "async", "throws", "rethrows", "else", ","}


class Token:
    __slots__ = ("kind", "text", "line", "newline_before")

    def __init__(self, kind, text, line, newline_before):
        self.kind = kind  # "word", "number", "op", "punct", "string" or "regex"
        self.text = text
        self.line = line
        self.newline_before = newline_before

    def __repr__(self):
        return f"Token({self.kind!r}, {self.text!r}, {self.line})"


class Lexer:
    """Splits Swift source into tokens. Comments go; a string or regex literal becomes one token,
    followed by each interpolation's code in parentheses."""

    def __init__(self, source):
        self.src = source
        self.i = 0
        self.line = 1
        self.newline = True
        self.tokens = []

    def peek(self, offset=0):
        j = self.i + offset
        return self.src[j] if j < len(self.src) else ""

    def advance(self, count=1):
        for _ in range(count):
            if self.i < len(self.src):
                if self.src[self.i] == "\n":
                    self.line += 1
                self.i += 1

    def emit(self, kind, text, line):
        self.tokens.append(Token(kind, text, line, self.newline))
        self.newline = False

    def run(self):
        self.code(until_paren=False)
        return self.tokens

    def code(self, until_paren):
        """Lexes code; inside a string's interpolation it stops at the `)` that closes it."""
        depth = 0
        while self.i < len(self.src):
            c = self.peek()
            if c == "\n":
                self.newline = True
                self.advance()
            elif c in " \t\r\f\v":
                self.advance()
            elif c == "/" and self.peek(1) == "/":
                while self.i < len(self.src) and self.peek() != "\n":
                    self.advance()
            elif c == "/" and self.peek(1) == "*":
                self.block_comment()
            elif c == '"' or (c == "#" and self.raw_delimiter() is not None):
                self.string()
            elif c == "/" and self.regex_can_start():
                self.bare_regex()
            elif c in IDENT_START or (c == "#" and self.peek(1) in IDENT_START):
                start, line = self.i, self.line
                self.advance()
                while self.peek() and self.peek() in IDENT_CHARS:
                    self.advance()
                self.emit("word", self.src[start:self.i], line)
            elif c == "`":
                start, line = self.i, self.line
                self.advance()
                while self.peek() and self.peek() not in "`\n":
                    self.advance()
                self.advance()
                # A backticked keyword is a plain name: `default`, `return`.
                self.emit("word", "`" + self.src[start + 1:self.i - 1] + "`", line)
            elif c.isdigit():
                start, line = self.i, self.line
                while self.peek() and (self.peek() in IDENT_CHARS or
                                       (self.peek() == "." and self.peek(1).isdigit())):
                    self.advance()
                self.emit("number", self.src[start:self.i], line)
            elif c == ".":
                start, line = self.i, self.line
                while self.peek() == ".":
                    self.advance()
                self.emit("op" if self.i - start > 1 else "punct", self.src[start:self.i], line)
            elif c in OPERATOR_CHARS:
                start, line = self.i, self.line
                while self.peek() and self.peek() in OPERATOR_CHARS:
                    if self.peek() == "/" and self.peek(1) in "/*" and self.i > start:
                        break
                    self.advance()
                self.emit("op", self.src[start:self.i], line)
            else:
                if until_paren:
                    if c == "(":
                        depth += 1
                    elif c == ")":
                        if depth == 0:
                            self.emit("punct", c, self.line)
                            self.advance()
                            return
                        depth -= 1
                self.emit("punct", c, self.line)
                self.advance()

    def block_comment(self):
        depth = 0
        while self.i < len(self.src):
            if self.peek() == "/" and self.peek(1) == "*":
                depth += 1
                self.advance(2)
            elif self.peek() == "*" and self.peek(1) == "/":
                depth -= 1
                self.advance(2)
                if depth == 0:
                    return
            else:
                self.advance()

    def raw_delimiter(self):
        """The number of `#`s opening a raw string (`#"…"#`) or regex (`#/…/#`) here, if any."""
        j = self.i
        while j < len(self.src) and self.src[j] == "#":
            j += 1
        if j > self.i and j < len(self.src) and self.src[j] in '"/':
            return j - self.i
        return None

    def string(self):
        line = self.line
        hashes = self.raw_delimiter() or 0
        self.advance(hashes)
        if self.peek() == "/":
            self.extended_regex(hashes, line)
            return
        self.emit("string", '""', line)
        multiline = self.src.startswith('"""', self.i)
        quote = '"""' if multiline else '"'
        self.advance(len(quote))
        close = quote + "#" * hashes
        escape = "\\" + "#" * hashes
        while self.i < len(self.src):
            if self.src.startswith(close, self.i):
                self.advance(len(close))
                break
            if self.src.startswith(escape, self.i):
                self.advance(len(escape))
                if self.peek() == "(":
                    # Interpolated code stays, in parentheses after the string: an `await` in it
                    # awaits.
                    self.emit("punct", "(", self.line)
                    self.advance()
                    self.code(until_paren=True)
                else:
                    self.advance()
            elif self.peek() == "\n" and not multiline:
                break
            else:
                self.advance()

    def extended_regex(self, hashes, line):
        self.advance()
        close = "/" + "#" * hashes
        while self.i < len(self.src) and not self.src.startswith(close, self.i):
            self.advance(2 if self.peek() == "\\" else 1)
        self.advance(len(close))
        self.emit("regex", "/regex/", line)

    def regex_can_start(self):
        """A bare `/regex/` stands where an operand goes, opens with no space and ends on its line."""
        if self.peek(1) in ("", " ", "\t", "\n", "=", "/", "*"):
            return False
        if self.tokens and not self.newline:
            last = self.tokens[-1]
            if last.kind in ("word", "number", "string", "regex") and last.text not in (
                    "return", "in", "await", "try", "throw", "case"):
                return False
            if last.text in (")", "]", "}") or last.text in ("?", "!"):
                return False
        end = self.src.find("\n", self.i)
        rest = self.src[self.i + 1:end if end != -1 else len(self.src)]
        escaped = False
        for ch in rest:
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == "/":
                return True
        return False

    def bare_regex(self):
        line = self.line
        self.advance()
        while self.i < len(self.src) and self.peek() not in "/\n":
            self.advance(2 if self.peek() == "\\" else 1)
        self.advance()
        self.emit("regex", "/regex/", line)


def match_braces(tokens):
    """Maps each brace's index to its partner's; an unbalanced brace maps to the end."""
    partner, stack = {}, []
    for i, token in enumerate(tokens):
        if token.kind != "punct":
            continue
        if token.text == "{":
            stack.append(i)
        elif token.text == "}" and stack:
            j = stack.pop()
            partner[i], partner[j] = j, i
    for j in stack:
        partner[j] = len(tokens)
    return partner


def statement_start(tokens, k):
    """The index of the first token of the statement whose `{` is at k."""
    depth = 0
    j = k - 1
    while j >= 0:
        t = tokens[j]
        if t.kind == "punct" and t.text in (")", "]"):
            depth += 1
        elif t.kind == "punct" and t.text in ("(", "["):
            if depth == 0:
                return j + 1
            depth -= 1
        elif depth == 0 and t.kind == "punct" and t.text in ("{", "}", ";"):
            return j + 1
        if depth == 0 and tokens[j].newline_before and j > 0:
            before, after = tokens[j - 1], tokens[j]
            continues = (before.text in CONTINUES_AFTER or after.text in CONTINUES_BEFORE or
                         (before.kind == "op" and not set(before.text) <= TYPE_END_CHARS) or
                         (after.kind == "op" and not set(after.text) <= TYPE_END_CHARS))
            if not continues:
                return j
        j -= 1
    return 0


def skip_attributes_and_modifiers(tokens, j, end):
    while j < end:
        t = tokens[j]
        if t.text == "@" and j + 1 < end:
            j += 2
            if j < end and tokens[j].text == "(" and not tokens[j].newline_before:
                depth = 0
                while j < end:
                    if tokens[j].text == "(":
                        depth += 1
                    elif tokens[j].text == ")":
                        depth -= 1
                        if depth == 0:
                            j += 1
                            break
                    j += 1
        elif t.kind == "word" and t.text in MODIFIERS:
            j += 1
            # `private(set)`, `nonisolated(unsafe)`, `unowned(safe)`
            if j + 2 < end and tokens[j].text == "(" and tokens[j + 2].text == ")":
                j += 3
        else:
            return j
    return j


def brace_kind(tokens, k):
    """Whether the `{` at k opens a "closure", a "function" body, a "type" or a "statement" block."""
    if k == 0:
        return "statement"
    prev = tokens[k - 1]
    if prev.kind == "op" and prev.text != "->" and not set(prev.text) <= TYPE_END_CHARS:
        return "closure"
    if prev.text in EXPRESSION_BEFORE and prev.kind in ("punct", "word"):
        return "closure"
    # `queue.async {` calls a method named like a keyword.
    member = k >= 2 and tokens[k - 2].text == "."
    if prev.kind == "word" and prev.text in STATEMENT_BEFORE and not member:
        return "statement"
    if prev.kind == "word" and prev.text in FUNCTION_BEFORE and not member:
        return "function"
    start = statement_start(tokens, k)
    first = skip_attributes_and_modifiers(tokens, start, k)
    # `case .loaded: Task {` on one line: what follows the label is the statement.
    while first < k and tokens[first].text in ("case", "default"):
        depth, j = 0, first
        while j < k:
            if tokens[j].text in ("(", "["):
                depth += 1
            elif tokens[j].text in (")", "]"):
                depth -= 1
            elif depth == 0 and tokens[j].text == ":":
                break
            j += 1
        if j >= k:
            return "statement"
        first = skip_attributes_and_modifiers(tokens, j + 1, k)
    if first >= k:
        return "closure"
    head = tokens[first].text
    if head in FUNCTION_KEYWORDS:
        return "function"
    if head in STATEMENT_KEYWORDS:
        return "statement"
    if head in TYPE_KEYWORDS:
        return "type"
    if head in ("var", "let"):
        # `let task = Task {` hands a closure on; `var body: some View {` is a computed property.
        depth = 0
        for t in tokens[first:k]:
            if t.text in ("(", "["):
                depth += 1
            elif t.text in (")", "]"):
                depth -= 1
            elif depth == 0 and t.text == "=":
                return "closure"
        return "function"
    return "closure"


class Finding:
    def __init__(self, line, do_line, catch_line):
        self.line = line
        self.do_line = do_line
        self.catch_line = catch_line

    def message(self):
        return (f"an async closure returns a value from both a `do` that awaits (line {self.do_line}) "
                f"and its `catch` (line {self.catch_line}), which Swift miscompiles at -O "
                "(swiftlang/swift#92698); build the value with `Result.awaiting` and return it once")


def scan_source(source):
    """Every `do` in source whose shape the check refuses, as Findings, in source order."""
    tokens = Lexer(source).run()
    partner = match_braces(tokens)
    kinds = {i: brace_kind(tokens, i) for i, t in enumerate(tokens)
             if t.kind == "punct" and t.text == "{"}

    def own_tokens(open_index):
        """The tokens of a block that belong to the closure or function around it: everything but
        what nested closures, functions and types hold."""
        i, end = open_index + 1, partner[open_index]
        while i < end:
            t = tokens[i]
            if t.kind == "punct" and t.text == "{" and kinds[i] != "statement":
                i = partner[i] + 1
                continue
            yield i, t
            i += 1

    def value_return(block):
        for i, t in own_tokens(block):
            if t.kind == "word" and t.text == "return" and i + 1 < len(tokens):
                after = tokens[i + 1]
                if not after.newline_before and after.text not in ("}", ";"):
                    return t
        return None

    def awaits(block):
        return any(t.kind == "word" and t.text == "await" for _, t in own_tokens(block))

    findings = []
    owners = []  # (kind, close index) of the closures and functions around the current token
    for i, t in enumerate(tokens):
        while owners and owners[-1][1] < i:
            owners.pop()
        if t.kind == "punct" and t.text == "{" and kinds[i] in ("closure", "function", "type"):
            owners.append((kinds[i], partner[i]))
            continue
        if not (t.kind == "word" and t.text == "do") or not owners or owners[-1][0] != "closure":
            continue
        body = next((j for j in range(i + 1, len(tokens))
                     if tokens[j].kind == "punct" and tokens[j].text == "{"), None)
        if body is None or kinds[body] != "statement":
            continue
        do_return = value_return(body)
        if do_return is None or not awaits(body):
            continue
        j = partner[body] + 1
        while j < len(tokens) and tokens[j].kind == "word" and tokens[j].text == "catch":
            clause = next((n for n in range(j + 1, len(tokens))
                           if tokens[n].kind == "punct" and tokens[n].text == "{"), None)
            if clause is None:
                break
            catch_return = value_return(clause)
            if catch_return is not None:
                findings.append(Finding(t.line, do_return.line, catch_return.line))
                break
            j = partner[clause] + 1
    return findings


def swift_files(paths):
    for path in paths:
        if path.is_file():
            if path.suffix == ".swift":
                yield path
            continue
        for folder, dirs, files in os.walk(path):
            dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS)
            for name in sorted(files):
                if name.endswith(".swift"):
                    yield pathlib.Path(folder) / name


def main(argv):
    paths = [pathlib.Path(arg) for arg in argv] or [ROOT / name for name in SCAN]
    missing = [str(p) for p in paths if not p.exists()]
    if missing:
        print(f"No such file or folder: {', '.join(missing)}", file=sys.stderr)
        return 2
    count, failed = 0, 0
    for path in swift_files(paths):
        count += 1
        source = path.read_text(encoding="utf-8", errors="replace")
        try:
            shown = path.resolve().relative_to(ROOT)
        except ValueError:
            shown = path
        for finding in scan_source(source):
            failed += 1
            print(f"{shown}:{finding.line}: error: {finding.message()}")
    if failed:
        print(f"{failed} closure(s) with the swiftlang/swift#92698 shape in {count} Swift files.",
              file=sys.stderr)
        return 1
    print(f"No closure returns from both a `do` that awaits and its `catch` ({count} Swift files).")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
