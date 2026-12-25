from __future__ import annotations

import json
import os
import re
import subprocess
import tempfile
from pathlib import Path
from urllib.parse import urlparse

NON_REPO_OWNERS = frozenset({
    "about", "account", "apps", "blog", "collections", "contact",
    "customer-stories", "enterprise", "events", "explore", "features",
    "gist", "issues", "login", "marketplace", "new", "notifications",
    "organizations", "orgs", "pricing", "pulls", "readme", "search",
    "security", "settings", "signup", "site", "solutions", "sponsors",
    "team", "topics", "trending", "users",
})

GITHUB_URL_RE = re.compile(
    r"https?://(?:www\.)?github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)(?:[/?#][^\s)\]>\"']*)?",
    re.IGNORECASE,
)
FM_RE = re.compile(r"\A---\r?\n(.*?)\r?\n---(?:\r?\n|\Z)", re.DOTALL)
VERDICT_WEIGHTS = {
    "promote": 3,
    "keep": 2,
    "ingest": 3,
    "reference": 1,
    "skip": -1,
    "reject": -2,
}


def split_frontmatter(text: str) -> tuple[str, str]:
    m = FM_RE.match(text)
    if not m:
        return "", text
    return m.group(1), text[m.end():]


def parse_simple_fm(fm_raw: str) -> dict[str, str]:
    out: dict[str, str] = {}
    for line in fm_raw.splitlines():
        if ":" not in line or line.startswith((" ", "\t", "-")):
            continue
        k, v = line.split(":", 1)
        out[k.strip().lower()] = v.strip().strip('"').strip("'")
    return out


def repo_slug_from_url(url: str) -> str | None:
    if not url:
        return None
    try:
        u = urlparse(url.strip())
    except ValueError:
        return None
    if (u.hostname or "").lower() not in {"github.com", "www.github.com"}:
        return None
    parts = [p for p in u.path.split("/") if p]
    if len(parts) < 2:
        return None
    owner, repo = parts[0].lower(), parts[1].lower()
    if repo.endswith(".git"):
        repo = repo[:-4]
    if not owner or not repo or owner in NON_REPO_OWNERS:
        return None
    return f"{owner}/{repo}"


def extract_body_github_repos(body: str, source_url: str = "") -> list[str]:
    own_slug = repo_slug_from_url(source_url)
    found: set[str] = set()
    for m in GITHUB_URL_RE.finditer(body):
        owner = m.group(1).lower()
        repo = m.group(2).rstrip(".,;:!?\"'").lower()
        if repo.endswith(".git"):
            repo = repo[:-4]
        if not owner or not repo or owner in NON_REPO_OWNERS:
            continue
        slug = f"{owner}/{repo}"
        if own_slug and slug == own_slug:
            continue
        found.add(slug)
    return sorted(found)


def index_existing_vault_repos(vault: Path) -> tuple[dict[str, str], dict[str, str]]:
    by_source: dict[str, str] = {}
    by_slug: dict[str, str] = {}
    for md in sorted(vault.rglob("*.md")):
        rel = md.relative_to(vault)
        if not rel.parts or rel.parts[0] == "Clippings" or any(p.startswith(".") for p in rel.parts):
            continue
        rel_s = rel.as_posix()
        stem = md.stem.lower()
        by_slug.setdefault(stem, rel_s)
        try:
            text = md.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        fm_raw, _ = split_frontmatter(text)
        fm = parse_simple_fm(fm_raw)
        slug = repo_slug_from_url(fm.get("source", ""))
        if slug:
            by_source.setdefault(slug, rel_s)
    return by_source, by_slug


def resolve_github_repo(slug: str, gh_bin: str = "gh") -> dict | None:
    try:
        proc = subprocess.run(
            [gh_bin, "api", f"repos/{slug}", "--jq", "{full_name: .full_name, stars: .stargazers_count}"],
            capture_output=True,
            text=True,
            timeout=20,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if proc.returncode != 0 or not proc.stdout.strip():
        return None
    try:
        data = json.loads(proc.stdout)
    except ValueError:
        return None
    full_name = data.get("full_name")
    if not isinstance(full_name, str) or "/" not in full_name:
        return None
    stars = data.get("stargazers_count", data.get("stars", 0))
    return {
        "full_name": full_name,
        "canonical": full_name.lower(),
        "stars": stars if isinstance(stars, int) else 0,
    }


def _match_existing(slug: str, by_source: dict[str, str], by_slug: dict[str, str]) -> str | None:
    low = slug.lower()
    if low in by_source:
        return by_source[low]
    owner, repo = low.split("/", 1)
    for key in (f"{owner}-{repo}", repo):
        if key in by_slug:
            return by_slug[key]
    return None


def _stamp_clip(path: Path, text: str, repos: list[str]) -> None:
    fm_raw, body = split_frontmatter(text)
    if not fm_raw:
        return
    repo_lines = "body_repos:\n" + "".join(f"  - {r}\n" for r in repos) if repos else "body_repos: []\n"
    new_fm = fm_raw.rstrip("\n") + "\nbody_repos_extracted: true\n" + repo_lines
    new_text = f"---\n{new_fm}---\n{body}"
    fd, tmp_name = tempfile.mkstemp(dir=str(path.parent), prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(new_text)
        os.replace(tmp_name, path)
    except BaseException:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def extract_and_rank_clip_body_repos(
    vault: Path,
    clips: list[Path],
    *,
    resolve: bool = False,
    api_budget: int = 20,
    limit: int = 25,
    dry_run: bool = True,
    gh_bin: str = "gh",
    resolver=None,
) -> dict:
    by_source, by_slug = index_existing_vault_repos(vault)
    candidates: dict[str, dict] = {}
    scanned = 0
    skipped_extracted = 0
    to_stamp: list[tuple[Path, str, list[str]]] = []

    for clip in clips:
        try:
            text = clip.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        fm_raw, body = split_frontmatter(text)
        fm = parse_simple_fm(fm_raw)
        if fm.get("body_repos_extracted", "").lower() == "true":
            skipped_extracted += 1
            continue
        scanned += 1
        repos = extract_body_github_repos(body, fm.get("source", ""))
        rel = clip.relative_to(vault).as_posix()
        verdict = fm.get("harvest_verdict") or fm.get("verdict") or fm.get("status") or ""
        v_score = VERDICT_WEIGHTS.get(verdict.lower(), 0)
        author = fm.get("author", "")
        for slug in repos:
            entry = candidates.setdefault(slug, {
                "mentioned": slug,
                "clips": [],
                "authors": set(),
                "verdict_score": 0,
            })
            if rel not in entry["clips"]:
                entry["clips"].append(rel)
                entry["verdict_score"] += v_score
            if author:
                entry["authors"].add(author)
        if not dry_run:
            to_stamp.append((clip, text, repos))

    resolve_fn = resolver or (lambda s: resolve_github_repo(s, gh_bin=gh_bin))
    api_used = 0
    existing_out: list[dict] = []
    renamed_out: list[dict] = []
    missing_all: list[dict] = []

    for slug in sorted(candidates):
        entry = candidates[slug]
        canonical = slug
        display_name = slug
        stars = 0
        if resolve and api_used < api_budget:
            info = resolve_fn(slug)
            api_used += 1
            if info:
                canonical = info["canonical"]
                display_name = info["full_name"]
                stars = info.get("stars", 0)

        note = _match_existing(canonical, by_source, by_slug) or _match_existing(slug, by_source, by_slug)
        if canonical != slug:
            renamed_out.append({
                "mentioned": slug,
                "canonical": canonical,
                "display_name": display_name,
                "existing_note": note,
                "mentions": len(entry["clips"]),
                "clips": sorted(entry["clips"]),
            })
        if note:
            existing_out.append({
                "mentioned": slug,
                "canonical": canonical,
                "existing_note": note,
                "mentions": len(entry["clips"]),
            })
            continue
        missing_all.append({
            "repo": canonical,
            "mentioned": slug,
            "display_name": display_name,
            "mentions": len(entry["clips"]),
            "distinct_authors": len(entry["authors"]),
            "verdict_score": entry["verdict_score"],
            "stars": stars,
            "clips": sorted(entry["clips"]),
        })

    missing_all.sort(key=lambda r: (-r["mentions"], -r["stars"], -r["verdict_score"], r["repo"]))
    capped = missing_all[:limit] if limit > 0 else missing_all

    if not dry_run:
        for clip, text, repos in to_stamp:
            _stamp_clip(clip, text, repos)

    return {
        "scanned_clips": scanned,
        "skipped_already_extracted": skipped_extracted,
        "api_calls_used": api_used,
        "existing": existing_out,
        "renamed": renamed_out,
        "missing": capped,
        "total_missing": len(missing_all),
        "truncated_by_limit": len(missing_all) > len(capped),
    }
