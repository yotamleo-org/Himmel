#!/usr/bin/env python3
"""vocab-expand.py -- bridge the old and new fleet vocabularies in a retrieval question.

The rename registry (scripts/lib/rename-aliases.tsv) pairs each old word with its new one
(console/chief, leg/worker, wave/parallel wave, ...). Docs use both, so a question in one
vocabulary misses the docs written in the other. This turns the question into a qmd query
document that asks it in both:

  doc query|search <question>
      Prints the query document: "lex: <question>", one "lex:" line per vocabulary swap
      (every old word to its new one, every new word to its old one) and, for query, a
      "vec: <question>" line. The lex lines drop filler words (shape_lex). A question that
      names no registry word passes through unchanged, so qmd keeps its own expansion, limits
      and scores. Either way a bare dash word ("-p", "--bg") is quoted first (quote_dash): qmd's
      lex parser reads a bare leading dash as a NOT, so a search for a flag would exclude the
      docs about it; quoted, it is the literal term. A deliberate NOT is written -"term".
      It prints the question unchanged when it is already a query document, or holds what a
      lex/vec line rejects (an odd number of double quotes, a -"negation" for query).
      A caller that sends typed legs itself (retrieval-eval) uses shape_lex(quote_flags=True)
      and shape_vec: qmd rejects a vec query holding a dash word.

  argv <verb> <arg>...
      Prints the qmd argv, NUL-separated: the question (every positional) replaced by the
      document. search is lex-only and qmd search reads no document, so an expanded search
      runs as query with --no-rerank appended: lex lines only, no model call. A question that
      only gains quotes keeps its verb. A verb other than query or search, or a question that
      does not change, prints the argv unchanged.

Fails open: an unreadable registry expands nothing.
"""
import re
import sys
from pathlib import Path

REGISTRY = Path(__file__).resolve().parent.parent / "lib" / "rename-aliases.tsv"
PREFIXES = ("lex:", "vec:", "hyde:", "intent:", "expand:")
STRING_OPTS = {
    "index", "context", "n", "min-score", "format", "collection", "filter", "match", "key-limit",
    "key-offset", "value-limit", "value-offset", "sort", "min-count", "name", "mask", "glob",
    "max-docs-per-batch", "max-batch-mb", "timeout", "l", "from", "max-bytes", "candidate-limit",
    "intent", "chunk-strategy", "port", "host",
}
SHORT_STRING = set("cCnl")
NEGATION = re.compile(r'(^|\s)-[\w"]')
STOPWORDS = frozenset(
    "a an the is are was were be been being do does did how what why when where who whom whose which "
    "of to in on at for from by with about into and or it its this that these those can could should "
    "would will there here as if than then i we you they he she me my our your their".split()
)


TOKEN = re.compile(r'[^\s"]*"[^"]*"[^\s"]*|\S+')


def quote_dash(question):
    return " ".join('"%s"' % t if t.startswith("-") and len(t) > 1 and '"' not in t else t
                    for t in TOKEN.findall(question))


def shape_lex(question, quote_flags=False):
    """question for a lex leg: filler words dropped, "quoted phrases" and every other token kept.
    A question of only filler words stays whole. quote_flags quotes a dash word (quote_dash)."""
    if quote_flags:
        question = quote_dash(question)
    keep = [t for t in TOKEN.findall(question) if '"' in t or t.strip("?,.;:!()").lower() not in STOPWORDS]
    return " ".join(keep) if keep else question


def shape_vec(question):
    """question for a vec leg: a leading dash word dropped (qmd rejects the whole vec query holding
    one, see validateSemanticQuery); "" when nothing is left."""
    return " ".join(t for t in question.split() if not NEGATION.match(t))


def rows(path=REGISTRY):
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except OSError:
        return []
    out = []
    for line in lines:
        cols = line.split("\t")
        if len(cols) == 6 and not line.startswith("#") and cols[0] != "old":
            out.append(cols)
    return out


def pairs(path=REGISTRY):
    """(old, new) word pairs, lowercase: prose rows as is, env, prefix and marker rows by the one word they swap."""
    seen = []
    for old, new, kind, *_ in rows(path):
        if kind == "prose":
            pair = (old.lower(), new.lower())
        elif kind in ("env", "env-prefix", "marker") and new not in (old, "pending-N2892"):
            o = [w for w in re.split(r"[_-]", old.lower()) if w]
            n = [w for w in re.split(r"[_-]", new.lower()) if w]
            while o and n and o[0] == n[0]:
                o, n = o[1:], n[1:]
            while o and n and o[-1] == n[-1]:
                o, n = o[:-1], n[:-1]
            if len(o) != 1 or len(n) != 1:
                continue
            pair = (o[0], n[0])
        else:
            continue
        if pair not in seen:
            seen.append(pair)
    return seen


def other_sense(path=REGISTRY):
    """Names that already use a new word in another sense: retrieval never aliases them."""
    return {old for old, _, kind, *_ in rows(path) if kind == "other-sense"}


def swap(text, direction, prs=None):
    """text with every old word made new (to-new) or every new word made old (to-old), in one pass."""
    prs = pairs() if prs is None else prs
    if not prs:
        return text
    target = {}
    for old, new in prs:
        if direction == "to-new":
            target.setdefault(old, new)
            target.setdefault(new, new)
        else:
            if new not in target or len(old) < len(target[new]):
                target[new] = old
            target[old] = old
    alt = "|".join(re.escape(w) for w in sorted(target, key=len, reverse=True))
    rx = re.compile(r"\b(" + alt + r")(s?)\b", re.IGNORECASE)

    def sub(m):
        word = target[m.group(1).lower()]
        if m.group(1)[0].isupper():
            word = word[0].upper() + word[1:]
        return word + m.group(2)

    return rx.sub(sub, text)


def _balance_quotes(text):
    if text.count('"') % 2 == 0:
        return text
    i = text.rindex('"')
    return " ".join((text[:i] + text[i + 1:]).split())


def _doc_to_lex_only(question):
    lex_lines = []
    converted = []
    for raw in question.splitlines():
        s = raw.lstrip()
        low = s.lower()
        if low.startswith("lex:"):
            s = _balance_quotes(s)
            if s[4:].strip():
                lex_lines.append(s)
        elif low.startswith(("vec:", "hyde:", "expand:")):
            body = _balance_quotes(s.split(":", 1)[1].strip())
            if body:
                converted.append(f"lex: {shape_lex(body, quote_flags=True)}")
    if lex_lines:
        return "\n".join(lex_lines)
    if converted:
        return "\n".join(converted)
    flat = _balance_quotes(" ".join(question.split()))
    if not flat:
        return question
    return f"lex: {shape_lex(flat, quote_flags=True)}"


def document(verb, question, prs=None, lex_only=False):
    """The query document for question, or question itself when it does not expand."""
    if "\n" in question or question.lstrip().lower().startswith(PREFIXES):
        if lex_only and verb == "query":
            return _doc_to_lex_only(question)
        return question
    if question.count('"') % 2:
        if not (lex_only and verb == "query") or not _balance_quotes(question):
            return question
        question = _balance_quotes(question)
    question = quote_dash(question)
    if verb == "query" and not lex_only and NEGATION.search(question):
        return question
    alts = [swap(question, d, prs) for d in ("to-new", "to-old")]
    swapped = any(a != question for a in alts)
    if not swapped and not lex_only:
        return question
    lines = []
    for line in ([question, *alts] if swapped else [question]):
        shaped = shape_lex(line)
        if shaped not in lines:
            lines.append(shaped)
    doc = [f"lex: {line}" for line in lines]
    if verb == "query" and not lex_only:
        doc.append(f"vec: {question}")
    return "\n".join(doc)


def argv(verb, args, prs=None, lex_only=False):
    """The qmd argv with the question expanded; unchanged when nothing expands."""
    if verb not in ("query", "search"):
        return [verb, *args]
    flags, positional, take, i = [], [], False, 0
    while i < len(args):
        a = args[i]
        if take:
            flags.append(a)
            take = False
        elif a == "--":
            positional.extend(args[i + 1:])
            break
        elif a.startswith("--"):
            flags.append(a)
            take = "=" not in a and a[2:] in STRING_OPTS
        elif a.startswith("-") and len(a) > 1:
            flags.append(a)
            for j, c in enumerate(a[1:], 1):
                if c in SHORT_STRING:
                    take = j == len(a) - 1
                    break
        else:
            positional.append(a)
        i += 1
    if not positional:
        return [verb, *args]
    question = " ".join(positional)
    doc = document(verb, question, prs, lex_only=lex_only)
    if doc == question:
        if lex_only and verb == "query" and "--no-rerank" not in flags:
            return ["query", *flags, "--no-rerank", "--", question]
        return [verb, *args]
    if not doc.startswith("lex: "):
        if lex_only and verb == "query" and "--no-rerank" not in flags:
            return ["query", *flags, "--no-rerank", "--", doc]
        return [verb, *flags, "--", doc]
    if verb == "search" or lex_only:
        extra = [] if "--no-rerank" in flags else ["--no-rerank"]
        return ["query", *flags, *extra, "--", doc]
    return ["query", *flags, "--", doc]


def main():
    args = sys.argv[1:]
    lex_only = False
    if len(args) >= 2 and args[1] == "--lex-only":
        lex_only = True
        args = [args[0], *args[2:]]
    if len(args) == 3 and args[0] == "doc" and args[1] in ("query", "search"):
        print(document(args[1], args[2], lex_only=lex_only))
        return 0
    if len(args) >= 2 and args[0] == "argv":
        sys.stdout.write("".join(a + "\0" for a in argv(args[1], args[2:], lex_only=lex_only)))
        return 0
    print("usage: vocab-expand.py doc [--lex-only] query|search <question> | argv [--lex-only] <verb> <arg>...", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
