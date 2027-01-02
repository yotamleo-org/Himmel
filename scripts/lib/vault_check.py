"""vault_check.py -- the weekly check of a notes vault: links that lead nowhere and notes nothing links to. Changes no note, calls no model.
Usage: python3 -I vault_check.py <vault> <report file>   Exit 2: wrong call or no such folder."""
import datetime
import importlib.util
import os
import pathlib
import sys

LINT = pathlib.Path(__file__).resolve().parents[2] / "marketplace/plugins/obsidian-triage/skills/vault-lint/vault_lint.py"


def main(argv):
    if len(argv) != 2 or not os.path.isdir(argv[0]):
        sys.stderr.write(__doc__ + "\n")
        return 2
    spec = importlib.util.spec_from_file_location("vault_lint", LINT)
    lint = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(lint)
    vault, report = argv
    cfg = lint.load_config(vault, None)
    ours = os.path.relpath(os.path.dirname(os.path.realpath(report)), os.path.realpath(vault))
    if not ours.startswith(".."):
        cfg["bulk_dirs"] = cfg["bulk_dirs"] + [os.path.basename(report) if ours == "." else ours.replace(os.sep, "/") + "/*"]
    cfg["orphan_exempt"] = cfg["orphan_exempt"] + ["*/sessions/*", "README.md", "About.md", "For all projects.md"]
    found = lint.lint(vault, cfg, datetime.date.today().isoformat())
    dead = sorted(f"- `{f['path']}`: `{f['detail']}`" for f in found["real"] if f["kind"] == "dead_link")
    alone = sorted(f"- `{f['path']}`" for f in found["real"] if f["kind"] == "orphan")
    text = "\n".join([
        "# Weekly check", "",
        f"{found['summary']['pages']} notes checked on {found['summary']['date']}. Nothing was changed.", "",
        f"## Links that lead nowhere: {len(dead)}", "", *dead, "",
        f"## Notes nothing links to: {len(alone)}", "", *alone, ""])
    half = f"{report}.{os.getpid()}"
    with open(half, "w", encoding="utf-8") as out:
        out.write(text)
    os.replace(half, report)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
