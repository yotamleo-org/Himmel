"""Select one batch of GitHub projects from saved clip harvests."""

import argparse
import json
import os
import re
import stat
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from lib.clip_body_repos import (
    NON_REPO_OWNERS,
    _match_existing,
    index_existing_vault_repos,
    resolve_github_repo,
)
from lib.clip_settings import load_sources, repos_off

BATCH_SIZE = 4
QUEUE = ".harvest-body-repos.jsonl"
DISMISSED = ".harvest-body-repos.dismissed"
SLUG = re.compile(r"[A-Za-z0-9_-][A-Za-z0-9_.-]*/[A-Za-z0-9_-][A-Za-z0-9_.-]*")


def normalize_slug(value):
    if isinstance(value, str) and SLUG.fullmatch(value):
        slug = value.lower()
        if slug.split("/", 1)[0] not in NON_REPO_OWNERS:
            return slug
    return None


def open_ledger(path, *, append=False):
    if path.is_symlink():
        raise ValueError(f"{path.name} must be a regular vault file")
    mode = "a" if append else "r"

    def open_regular(name, flags):
        fd = os.open(name, flags | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0), 0o600)
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            os.close(fd)
            raise ValueError(f"{path.name} must be a regular vault file")
        return fd

    return open(path, mode, encoding="utf-8", opener=open_regular)


def saved_rows(queue):
    for line_number, line in enumerate(queue, 1):
        try:
            entries = json.loads(line)
            if not isinstance(entries, list) or not all(isinstance(row, dict) for row in entries):
                raise ValueError("expected an array of objects")
        except ValueError as exc:
            raise ValueError(f"invalid {QUEUE} at line {line_number}") from exc
        yield from entries


def select_batch(queue, vault, budget, dismissed, result):
    notes = index_existing_vault_repos(vault)
    examined = set()
    selected = set()
    for row in saved_rows(queue):
        slug = normalize_slug(row.get("repo"))
        if not slug or slug in examined or slug in selected:
            continue
        aliases = row.get("aliases", [])
        names = [slug]
        if isinstance(aliases, list):
            names.extend(alias for value in aliases if (alias := normalize_slug(value)))
        if any(name in dismissed or _match_existing(name, *notes) for name in names):
            continue
        examined.add(slug)
        info = resolve_github_repo(slug, gh_bin=os.environ.get("GH_BIN", "gh"))
        result["lookups"] += 1
        canonical = normalize_slug(info.get("canonical"))
        if info["status"] == "not_found":
            result["not_found"].append(slug)
        elif not canonical:
            result["unresolved"].append(slug)
            break
        elif canonical not in selected and canonical not in dismissed and not _match_existing(canonical, *notes):
            selected.add(canonical)
            result["urls"].append(f"https://github.com/{canonical}")
        if len(selected) == BATCH_SIZE or result["lookups"] == budget:
            break


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("vault", type=Path)
    options = parser.add_mutually_exclusive_group()
    options.add_argument("--api-budget", type=int, default=20, help="maximum repository lookups")
    options.add_argument("--dismiss", metavar="OWNER/REPO")
    args = parser.parse_args()
    if args.api_budget < 0:
        parser.error("--api-budget must be nonnegative")
    if not (args.vault / ".obsidian").is_dir():
        parser.error("expected a vault directory with .obsidian")

    try:
        dismissal_path = args.vault / DISMISSED
        if args.dismiss is not None:
            slug = normalize_slug(args.dismiss)
            if not slug:
                parser.error("--dismiss expects owner/repo")
            with open_ledger(dismissal_path, append=True) as out:
                print(slug, file=out)
            return

        dismissed = set()
        try:
            with open_ledger(dismissal_path) as ledger:
                dismissed = {line.strip().lower() for line in ledger}
        except FileNotFoundError:
            pass

        result = {"lookups": 0, "urls": [], "not_found": [], "unresolved": []}
        off = repos_off(load_sources(args.vault))
        if off:
            result["off"] = off
        elif args.api_budget:
            try:
                queue = open_ledger(args.vault / QUEUE)
            except FileNotFoundError:
                pass
            else:
                with queue:
                    select_batch(queue, args.vault, args.api_budget, dismissed, result)
        print(json.dumps(result))
    except (OSError, ValueError) as exc:
        parser.error(str(exc))


if __name__ == "__main__":
    main()
