from __future__ import annotations

import json
import os
import re
import stat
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
FM_EMPTY_RE = re.compile(r"\A---\r?\n---(?:\r?\n|\Z)")
VERDICT_WEIGHTS = {
    "promote": 3,
    "keep": 2,
    "ingest": 3,
    "reference": 1,
    "skip": -1,
    "reject": -2,
}


def split_frontmatter(text: str) -> tuple[bool, str, str]:
    m = FM_RE.match(text)
    if m:
        return True, m.group(1), text[m.end():]
    m_empty = FM_EMPTY_RE.match(text)
    if m_empty:
        return True, "", text[m_empty.end():]
    return False, "", text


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
        try:
            text = md.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        _, fm_raw, _ = split_frontmatter(text)
        fm = parse_simple_fm(fm_raw)
        slug = repo_slug_from_url(fm.get("source", ""))
        if slug:
            by_source.setdefault(slug, rel_s)
        else:
            by_slug.setdefault(stem, rel_s)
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


def _strip_existing_body_repo_keys(fm_raw: str) -> list[str]:
    kept: list[str] = []
    skip_block = False
    for line in fm_raw.splitlines():
        if skip_block:
            if line.startswith((" ", "\t")):
                continue
            skip_block = False
        if not line.startswith((" ", "\t")) and ":" in line:
            key = line.split(":", 1)[0].strip().lower()
            if key == "body_repos_extracted":
                continue
            if key == "body_repos":
                skip_block = True
                continue
        kept.append(line)
    return kept


def _stamp_clip(path: Path, repos: list[str]) -> bool:
    st = path.stat()
    raw_bytes = path.read_bytes()
    text = raw_bytes.decode("utf-8", errors="replace")
    nl = "\r\n" if "\r\n" in text else "\n"
    has_fm, fm_raw, body = split_frontmatter(text)
    if has_fm and parse_simple_fm(fm_raw).get("body_repos_extracted", "").lower() == "true":
        return False

    extra = ["body_repos_extracted: true"]
    if repos:
        extra.append("body_repos:")
        extra.extend(f"  - {r}" for r in repos)
    else:
        extra.append("body_repos: []")

    if has_fm:
        fm_lines = _strip_existing_body_repo_keys(fm_raw)
        fm_lines.extend(extra)
        new_fm = nl.join(fm_lines)
        new_text = f"---{nl}{new_fm}{nl}---{nl}{body}"
    else:
        new_fm = nl.join(extra)
        new_text = f"---{nl}{new_fm}{nl}---{nl}{text}"

    fd, tmp_name = tempfile.mkstemp(dir=str(path.parent), prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(fd, "wb") as fh:
            fh.write(new_text.encode("utf-8"))
        os.chmod(tmp_name, stat.S_IMODE(st.st_mode))
        os.replace(tmp_name, path)
    except BaseException:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise
    return True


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
    raw_candidates: dict[str, dict] = {}
    clip_verdicts: dict[str, int] = {}
    scanned = 0
    skipped_extracted = 0
    clip_records: list[tuple[Path, str, list[str]]] = []

    for clip in clips:
        try:
            text = clip.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        _, fm_raw, body = split_frontmatter(text)
        fm = parse_simple_fm(fm_raw)
        if fm.get("body_repos_extracted", "").lower() == "true":
            skipped_extracted += 1
            continue
        scanned += 1
        repos = extract_body_github_repos(body, fm.get("source", ""))
        rel = clip.relative_to(vault).as_posix()
        verdict = fm.get("harvest_verdict") or fm.get("verdict") or fm.get("status") or ""
        v_score = VERDICT_WEIGHTS.get(verdict.lower(), 0)
        clip_verdicts[rel] = v_score
        author = fm.get("author", "")
        for slug in repos:
            entry = raw_candidates.setdefault(slug, {
                "clips": set(),
                "authors": set(),
            })
            entry["clips"].add(rel)
            if author:
                entry["authors"].add(author)
        clip_records.append((clip, rel, repos))

    resolve_fn = resolver or (lambda s: resolve_github_repo(s, gh_bin=gh_bin))
    api_used = 0
    unresolved_slugs: set[str] = set()
    slug_to_canon: dict[str, str] = {}
    slug_display: dict[str, str] = {}
    slug_stars: dict[str, int] = {}

    for slug in sorted(raw_candidates):
        canonical = slug
        display_name = slug
        stars = 0
        if resolve and slug not in by_source:
            if api_used < api_budget:
                info = resolve_fn(slug)
                api_used += 1
                if info:
                    canonical = info["canonical"]
                    display_name = info["full_name"]
                    stars = info.get("stars", 0)
                else:
                    unresolved_slugs.add(slug)
            else:
                unresolved_slugs.add(slug)
        slug_to_canon[slug] = canonical
        slug_display[slug] = display_name
        slug_stars[slug] = stars

    merged: dict[str, dict] = {}
    for slug in sorted(raw_candidates):
        canon = slug_to_canon[slug]
        entry = raw_candidates[slug]
        bucket = merged.setdefault(canon, {
            "aliases": [],
            "clips": set(),
            "authors": set(),
            "display_name": slug_display[slug],
            "stars": 0,
        })
        bucket["aliases"].append(slug)
        bucket["clips"].update(entry["clips"])
        bucket["authors"].update(entry["authors"])
        if slug_stars[slug] >= bucket["stars"]:
            bucket["stars"] = slug_stars[slug]
        if slug_display[slug].lower() == canon and slug_display[slug] != canon:
            bucket["display_name"] = slug_display[slug]

    existing_out: list[dict] = []
    renamed_out: list[dict] = []
    missing_all: list[dict] = []
    existing_canons: set[str] = set()

    for slug in sorted(raw_candidates):
        canon = slug_to_canon[slug]
        if canon != slug:
            note = _match_existing(canon, by_source, by_slug) or _match_existing(slug, by_source, by_slug)
            renamed_out.append({
                "mentioned": slug,
                "canonical": canon,
                "display_name": slug_display[slug],
                "existing_note": note,
                "mentions": len(raw_candidates[slug]["clips"]),
                "clips": sorted(raw_candidates[slug]["clips"]),
            })

    for canon in sorted(merged):
        bucket = merged[canon]
        note = _match_existing(canon, by_source, by_slug)
        if not note:
            for alias in bucket["aliases"]:
                note = _match_existing(alias, by_source, by_slug)
                if note:
                    break
        if note:
            existing_canons.add(canon)
            for alias in bucket["aliases"]:
                existing_out.append({
                    "mentioned": alias,
                    "canonical": canon,
                    "existing_note": note,
                    "mentions": len(raw_candidates[alias]["clips"]),
                })
            continue
        clips_sorted = sorted(bucket["clips"])
        verdict_score = sum(clip_verdicts.get(c, 0) for c in clips_sorted)
        missing_all.append({
            "repo": canon,
            "mentioned": bucket["aliases"][0],
            "aliases": bucket["aliases"],
            "display_name": bucket["display_name"],
            "mentions": len(clips_sorted),
            "distinct_authors": len(bucket["authors"]),
            "verdict_score": verdict_score,
            "stars": bucket["stars"],
            "clips": clips_sorted,
        })

    missing_all.sort(key=lambda r: (-r["mentions"], -r["stars"], -r["verdict_score"], r["repo"]))
    capped = missing_all[:limit] if limit > 0 else missing_all
    emitted_canons = {r["repo"] for r in capped}

    stamped_clips = 0
    deferred_stamp_clips = 0
    stamp_errors: list[dict] = []
    if not dry_run:
        for clip, rel, repos in clip_records:
            if any(s in unresolved_slugs for s in repos):
                deferred_stamp_clips += 1
                continue
            canon_repos = sorted({slug_to_canon[s] for s in repos})
            if any(c not in existing_canons and c not in emitted_canons for c in canon_repos):
                deferred_stamp_clips += 1
                continue
            try:
                if _stamp_clip(clip, canon_repos):
                    stamped_clips += 1
            except OSError as exc:
                stamp_errors.append({"clip": rel, "error": str(exc)})

    return {
        "scanned_clips": scanned,
        "skipped_already_extracted": skipped_extracted,
        "stamped_clips": stamped_clips,
        "deferred_stamp_clips": deferred_stamp_clips,
        "api_calls_used": api_used,
        "unresolved_slugs": sorted(unresolved_slugs),
        "existing": existing_out,
        "renamed": renamed_out,
        "missing": capped,
        "total_missing": len(missing_all),
        "truncated_by_limit": len(missing_all) > len(capped),
        "stamp_errors": stamp_errors,
    }
