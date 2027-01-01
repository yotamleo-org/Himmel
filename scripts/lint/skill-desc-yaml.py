#!/usr/bin/env python3
import sys
if not sys.flags.isolated and not getattr(sys.flags, "safe_path", False):
    sys.path = [p for p in sys.path[1:] if p not in ("", ".")]
import os

try:
    import yaml
except ImportError:
    sys.stderr.write("skill-desc-yaml: cannot import yaml\n")
    sys.exit(3)


def description_block(lines):
    if not lines or lines[0].rstrip() != "---":
        return None
    for i in range(1, len(lines)):
        if lines[i].rstrip() == "---":
            end = i
            break
    else:
        return None
    for i in range(1, end):
        if lines[i].startswith("description:"):
            block = [lines[i]]
            for line in lines[i + 1:end]:
                if line.strip() == "" or line[0] in " \t":
                    block.append(line)
                else:
                    break
            return lines[i][len("description:"):].strip(), block[1:], "\n".join(block) + "\n"
    return None


def one_line(text):
    return " ".join(str(text).split())


def header_block(lines):
    if not lines or lines[0].rstrip() != "---":
        return None
    for i in range(1, len(lines)):
        if lines[i].rstrip() == "---":
            return "\n".join(lines[1:i]) + "\n"
    return False


def header_findings(lines):
    block = header_block(lines)
    if block is None:
        return []
    if block is False:
        return [("[frontmatter-yaml-error]",
                 "frontmatter opens with --- but has no closing --- line")]
    try:
        doc = yaml.safe_load(block)
    except yaml.YAMLError as exc:
        first = str(exc).strip().splitlines()[0] if str(exc).strip() else type(exc).__name__
        mark = getattr(exc, "problem_mark", None)
        where = " at line %d" % (mark.line + 2) if mark is not None else ""
        return [("[frontmatter-yaml-error]",
                 "frontmatter does not parse as YAML%s (%s) — quote the value" % (where, one_line(first)))]
    if not isinstance(doc, dict) and block.strip():
        return [("[frontmatter-yaml-error]",
                 "frontmatter parses as %s, not a key: value mapping" % type(doc).__name__)]
    return []


def check(path):
    with open(path, encoding="utf-8", errors="replace") as fh:
        lines = fh.read().splitlines()
    found = description_block(lines)
    desc = [] if found is None else description_findings(found)
    if any(tag == "[desc-yaml-error]" for tag, _ in desc):
        return desc
    if os.path.basename(path) != "SKILL.md":
        desc += header_findings(lines)
    return desc


def description_findings(found):
    key_value, continuation, block = found
    try:
        doc = yaml.safe_load(block)
    except yaml.YAMLError as exc:
        first = str(exc).strip().splitlines()[0] if str(exc).strip() else type(exc).__name__
        return [("[desc-yaml-error]",
                 "description does not parse as YAML (%s) — quote it" % one_line(first))]
    value = doc.get("description") if isinstance(doc, dict) else None
    if value is None or value == "":
        return [("[desc-yaml-error]", "description parses as empty, not text — quote it")]
    if not isinstance(value, str):
        return [("[desc-yaml-error]",
                 "description parses as %s, not text — quote it" % type(value).__name__)]
    if key_value[:1] in ('"', "'", "|", ">"):
        return []
    parts = [key_value] + [c.strip() for c in continuation]
    written = " ".join(" ".join(parts).split())
    read = " ".join(value.split())
    if len(read) < len(written):
        return [("[desc-truncated]",
                 "description reads %d chars as YAML but %d are written — quote it"
                 % (len(read), len(written)))]
    return []


def main(argv):
    if len(argv) < 2 or argv[1] in ("-h", "--help"):
        sys.stderr.write("usage: skill-desc-yaml.py PATH...\n")
        return 2
    for index, path in enumerate(argv[1:]):
        for tag, message in check(path):
            sys.stdout.write("%d\t%s\t%s\n" % (index, tag, one_line(message)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
