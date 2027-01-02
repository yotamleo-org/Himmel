from __future__ import annotations

import contextlib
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

TOOL_NOTE_DIRS = frozenset({"tech", "tools", "projects", "software"})
TOOL_NOTE_TYPES = frozenset({"tech", "tool", "tools", "repo", "repository", "library", "project", "software"})

GITHUB_URL_RE = re.compile(
    r"(?:https?://|(?:^|(?<=[\s(\[<>\"'`*_])))(?:www\.)?github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)(?:[/?#][^\s)\]>\"'`]*)?",
    re.IGNORECASE,
)
FM_RE = re.compile(r"\A---\r?\n(.*?)\r?\n---(?:\r?\n|\Z)", re.DOTALL)
FM_EMPTY_RE = re.compile(r"\A---\r?\n---(?:\r?\n|\Z)")
HARVESTED_AT_RE = re.compile(r"^harvested_at:[ \t]*([^\r\n]*)", re.MULTILINE)
_EMPTY_HARVESTED_RE = re.compile(r"^(?:(?:null|~|\"\"|'')(?:[ \t]+#.*)?|#.*)?[ \t]*$", re.IGNORECASE)
VERDICT_WEIGHTS = {
    "promote": 3,
    "keep": 2,
    "ingest": 3,
    "integrate": 3,
    "take-parts": 2,
    "inspire": 1,
    "reference": 1,
    "evidence": 2,
    "triaged": 1,
    "done": 1,
    "archived": 1,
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


def parse_fm_list(fm_raw: str, key: str) -> list[str]:
    target = key.lower()
    items: list[str] = []
    in_key = False
    for line in fm_raw.splitlines():
        if in_key:
            if not line.strip() or line.startswith((" ", "\t", "- ", "-\t")) or line == "-":
                s = line.strip()
                if s.startswith(("- ", "-\t")):
                    v = s[2:].strip().strip('"').strip("'").lower()
                    if v and "/" in v:
                        items.append(v)
                continue
            in_key = False
        if not line.startswith((" ", "\t")) and ":" in line:
            k, rest = line.split(":", 1)
            if k.strip().lower() == target:
                rest_s = rest.strip()
                if rest_s.startswith("[") and rest_s.endswith("]"):
                    for part in rest_s[1:-1].split(","):
                        v = part.strip().strip('"').strip("'").lower()
                        if v and "/" in v:
                            items.append(v)
                elif not rest_s or rest_s.startswith("#"):
                    in_key = True
    return items


def is_harvested(fm_raw: str) -> bool:
    return any(not _EMPTY_HARVESTED_RE.match(m.group(1)) for m in HARVESTED_AT_RE.finditer(fm_raw))


def repo_slug_from_url(url: str) -> str | None:
    if not url:
        return None
    raw = re.split(r"\s#", url.strip(), maxsplit=1)[0].strip().strip("\"'")
    if raw.lower().startswith(("github.com/", "www.github.com/")):
        raw = "https://" + raw
    try:
        u = urlparse(raw)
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
        repo = m.group(2).rstrip(".,;:!?\"'`").lower()
        if m.start() > 0 and body[m.start() - 1] == "_":
            repo = repo.rstrip("_").rstrip(".,;:!?\"'`")
        if repo.endswith(".git"):
            repo = repo[:-4]
        if not owner or not repo or owner in NON_REPO_OWNERS:
            continue
        slug = f"{owner}/{repo}"
        if own_slug and slug == own_slug:
            continue
        found.add(slug)
    return sorted(found)


def _is_tool_note(rel: Path, fm: dict[str, str]) -> bool:
    dir_parts = {p.lower() for p in rel.parts[:-1]}
    if dir_parts & TOOL_NOTE_DIRS:
        return True
    for key in ("type", "category"):
        if fm.get(key, "").lower() in TOOL_NOTE_TYPES:
            return True
    return False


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
            text = md.read_bytes().decode("utf-8", errors="replace")
        except OSError:
            continue
        _, fm_raw, _ = split_frontmatter(text)
        fm = parse_simple_fm(fm_raw)
        slug = repo_slug_from_url(fm.get("source", ""))
        if slug:
            by_source.setdefault(slug, rel_s)
        elif _is_tool_note(rel, fm):
            by_slug.setdefault(stem, rel_s)
    return by_source, by_slug


def resolve_github_repo(slug: str, gh_bin: str = "gh") -> dict:
    try:
        proc = subprocess.run(
            [gh_bin, "api", f"repos/{slug}", "--hostname", "github.com", "--jq", "{full_name: .full_name, stars: .stargazers_count}"],
            capture_output=True,
            text=True,
            timeout=20,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return {"status": "error"}
    if proc.returncode != 0:
        combined = f"{proc.stderr or ''}\n{proc.stdout or ''}"
        if re.search(r"\bHTTP 404\b", combined):
            return {"status": "not_found"}
        return {"status": "error"}
    if not proc.stdout.strip():
        return {"status": "error"}
    try:
        data = json.loads(proc.stdout)
    except ValueError:
        return {"status": "error"}
    full_name = data.get("full_name")
    if not isinstance(full_name, str) or "/" not in full_name:
        return {"status": "error"}
    stars = data.get("stargazers_count", data.get("stars", 0))
    return {
        "status": "ok",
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


def _clip_verdict_score(rel: str, fm: dict[str, str]) -> int:
    for key in ("harvest_verdict", "triage_verdict", "verdict", "disposition", "status"):
        val = fm.get(key, "").lower()
        if val in VERDICT_WEIGHTS:
            return VERDICT_WEIGHTS[val]
    parts = rel.split("/")
    if "_evidence" in parts:
        return 2
    if "_done" in parts:
        return 1
    return 0


def _stamp_clip(
    path: Path,
    repos: list[str],
    *,
    lock_fn=None,
    expected_bytes: bytes | None = None,
) -> bool:
    raw_bytes = path.read_bytes() if expected_bytes is None else expected_bytes
    text = raw_bytes.decode("utf-8")
    m_nl = re.search(r"\r\n|\n", text)
    nl = m_nl.group(0) if m_nl else "\n"
    has_fm, fm_raw, body = split_frontmatter(text)
    fm = parse_simple_fm(fm_raw)
    if fm.get("body_repos_extracted", "").lower() == "true":
        return False
    if "body_repos" in fm or "body_repos_extracted" in fm:
        raise RuntimeError("the clip already has a body_repos key; delete body_repos and body_repos_extracted to have it read again")

    extra = ["body_repos_extracted: true"]
    if repos:
        extra.append("body_repos:")
        extra.extend(f"  - {r}" for r in repos)
    else:
        extra.append("body_repos: []")

    if has_fm:
        new_fm = nl.join([*re.split(r"\r?\n", fm_raw), *extra])
        new_text = f"---{nl}{new_fm}{nl}---{nl}{body}"
    else:
        new_fm = nl.join(extra)
        new_text = f"---{nl}{new_fm}{nl}---{nl}{text}"

    expect_text = text.replace("\r\n", "\n").replace("\r", "\n")
    ctx = lock_fn(path, expect=expect_text) if lock_fn is not None else contextlib.nullcontext()
    with ctx:
        st = path.stat()
        fd, tmp_name = tempfile.mkstemp(dir=str(path.parent), prefix=".harvest-", suffix=".tmp")
        try:
            with os.fdopen(fd, "wb") as fh:
                fh.write(new_text.encode("utf-8"))
                fh.flush()
                os.fsync(fh.fileno())
            os.chmod(tmp_name, stat.S_IMODE(st.st_mode))
            if path.read_bytes() != raw_bytes:
                raise RuntimeError("the clip changed since it was read")
            os.replace(tmp_name, path)
        except BaseException:
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
            raise
    return True


def _scan_clips_for_body_repos(
    vault: Path,
    clips: list[Path],
) -> tuple[dict[str, dict], dict[str, dict], dict[str, int], list[tuple[Path, str, list[str], bytes]], tuple[int, int, int]]:
    raw_candidates: dict[str, dict] = {}
    prior_mentions: dict[str, dict] = {}
    clip_verdicts: dict[str, int] = {}
    scanned = 0
    skipped_extracted = 0
    skipped_unharvested = 0
    clip_records: list[tuple[Path, str, list[str], bytes]] = []

    for clip in clips:
        try:
            raw_bytes = clip.read_bytes()
        except OSError:
            continue
        text = raw_bytes.decode("utf-8", errors="replace")
        has_fm, fm_raw, body = split_frontmatter(text)
        fm = parse_simple_fm(fm_raw) if has_fm else {}
        rel = clip.relative_to(vault).as_posix()
        v_score = _clip_verdict_score(rel, fm)
        author = fm.get("author", "").strip().lower()

        if not has_fm or not is_harvested(fm_raw):
            skipped_unharvested += 1
            continue

        if fm.get("body_repos_extracted", "").lower() == "true":
            skipped_extracted += 1
            clip_verdicts[rel] = v_score
            for slug in parse_fm_list(fm_raw, "body_repos"):
                pe = prior_mentions.setdefault(slug, {"clips": set(), "authors": set()})
                pe["clips"].add(rel)
                if author:
                    pe["authors"].add(author)
            continue

        scanned += 1
        repos = extract_body_github_repos(body, fm.get("source", ""))
        clip_verdicts[rel] = v_score
        for slug in repos:
            entry = raw_candidates.setdefault(slug, {"clips": set(), "authors": set()})
            entry["clips"].add(rel)
            if author:
                entry["authors"].add(author)
        clip_records.append((clip, rel, repos, raw_bytes))

    return raw_candidates, prior_mentions, clip_verdicts, clip_records, (scanned, skipped_extracted, skipped_unharvested)


def _resolve_candidate_slugs(
    order_slugs: list[str],
    by_source: dict[str, str],
    by_slug: dict[str, str],
    api_budget: int,
    gh_bin: str,
) -> tuple[int, set[str], set[str], dict[str, str], dict[str, str], dict[str, int]]:
    api_used = 0
    unresolved_slugs: set[str] = set()
    not_found_slugs: set[str] = set()
    slug_to_canon: dict[str, str] = {}
    slug_display: dict[str, str] = {}
    slug_stars: dict[str, int] = {}

    for slug in order_slugs:
        canonical = slug
        display_name = slug
        stars = 0
        if api_used < api_budget:
            info = resolve_github_repo(slug, gh_bin=gh_bin)
            api_used += 1
            if info["status"] == "ok":
                canonical = info["canonical"]
                display_name = info["full_name"]
                stars = info.get("stars", 0)
            elif info["status"] == "not_found":
                if not _match_existing(slug, by_source, by_slug):
                    not_found_slugs.add(slug)
            else:
                unresolved_slugs.add(slug)
        else:
            unresolved_slugs.add(slug)
        slug_to_canon[slug] = canonical
        slug_display[slug] = display_name
        slug_stars[slug] = stars

    return api_used, unresolved_slugs, not_found_slugs, slug_to_canon, slug_display, slug_stars


def _classify_merged_buckets(
    merged: dict[str, dict],
    raw_candidates: dict[str, dict],
    clip_verdicts: dict[str, int],
    by_source: dict[str, str],
    by_slug: dict[str, str],
) -> tuple[list[dict], list[dict], set[str]]:
    existing_out: list[dict] = []
    missing_all: list[dict] = []
    existing_canons: set[str] = set()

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

    return existing_out, missing_all, existing_canons


def _eligible_canon_repos(
    repos: list[str],
    unresolved_slugs: set[str],
    not_found_slugs: set[str],
    slug_to_canon: dict[str, str],
    known_canons: set[str],
) -> list[str] | None:
    if any(s in unresolved_slugs for s in repos):
        return None
    live_repos = [s for s in repos if s not in not_found_slugs]
    canon_repos = sorted({slug_to_canon[s] for s in live_repos})
    if any(c not in known_canons for c in canon_repos):
        return None
    return canon_repos


def extract_and_rank_clip_body_repos(
    vault: Path,
    clips: list[Path],
    *,
    resolve: bool = False,
    api_budget: int = 20,
    limit: int = 25,
    stamp_limit: int = 50,
    dry_run: bool = True,
    gh_bin: str = "gh",
    lock_fn=None,
) -> dict:
    by_source, by_slug = index_existing_vault_repos(vault)
    raw_candidates, prior_mentions, clip_verdicts, clip_records, counts = _scan_clips_for_body_repos(vault, clips)
    scanned, skipped_extracted, skipped_unharvested = counts

    empty_prior: dict[str, set[str]] = {"authors": set(), "clips": set()}
    order_slugs = sorted(
        raw_candidates,
        key=lambda s: (
            -len(raw_candidates[s]["authors"] | prior_mentions.get(s, empty_prior)["authors"]),
            -len(raw_candidates[s]["clips"] | prior_mentions.get(s, empty_prior)["clips"]),
            s,
        ),
    )
    if resolve:
        api_used, unresolved_slugs, not_found_slugs, slug_to_canon, slug_display, slug_stars = _resolve_candidate_slugs(
            order_slugs, by_source, by_slug, api_budget, gh_bin,
        )
    else:
        api_used = 0
        unresolved_slugs = set()
        not_found_slugs = set()
        slug_to_canon = {slug: slug for slug in order_slugs}
        slug_display = {slug: slug for slug in order_slugs}
        slug_stars = {slug: 0 for slug in order_slugs}

    merged: dict[str, dict] = {}
    for slug in sorted(raw_candidates):
        if slug in not_found_slugs:
            continue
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
        for prior_key in (slug, canon):
            if prior_key in prior_mentions:
                bucket["clips"].update(prior_mentions[prior_key]["clips"])
                bucket["authors"].update(prior_mentions[prior_key]["authors"])
        if slug_stars[slug] >= bucket["stars"]:
            bucket["stars"] = slug_stars[slug]
        if slug_display[slug].lower() == canon and slug_display[slug] != canon:
            bucket["display_name"] = slug_display[slug]

    renamed_out: list[dict] = []
    for slug in sorted(raw_candidates):
        if slug in not_found_slugs:
            continue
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

    existing_out, missing_all, existing_canons = _classify_merged_buckets(
        merged, raw_candidates, clip_verdicts, by_source, by_slug,
    )

    missing_all.sort(key=lambda r: (-r["distinct_authors"], -r["mentions"], -r["stars"], -r["verdict_score"], r["repo"]))
    capped = missing_all[:limit] if limit > 0 else missing_all
    emitted_canons = {r["repo"] for r in capped}

    stamped_clips = 0
    deferred_stamp_clips = 0
    stamping_skipped_reason: str | None = None
    stamp_errors: list[dict] = []
    if not dry_run:
        if not resolve:
            stamping_skipped_reason = "resolve-redirects-off"
            deferred_stamp_clips = sum(1 for _, _, repos, _ in clip_records if repos)
        else:
            if capped:
                with open(vault / ".harvest-body-repos.jsonl", "a", encoding="utf-8") as fh:
                    fh.write(json.dumps(capped) + "\n")
            known_canons = existing_canons | emitted_canons
            for clip, rel, repos, raw_bytes in clip_records:
                if not repos:
                    continue
                canon_repos = _eligible_canon_repos(
                    repos, unresolved_slugs, not_found_slugs, slug_to_canon, known_canons,
                )
                if canon_repos is None:
                    deferred_stamp_clips += 1
                    continue
                if stamped_clips >= stamp_limit:
                    deferred_stamp_clips += 1
                    continue
                try:
                    if _stamp_clip(clip, canon_repos, lock_fn=lock_fn, expected_bytes=raw_bytes):
                        stamped_clips += 1
                except Exception as exc:
                    stamp_errors.append({"clip": rel, "error": str(exc)})

    return {
        "scanned_clips": scanned,
        "skipped_already_extracted": skipped_extracted,
        "skipped_unharvested": skipped_unharvested,
        "stamped_clips": stamped_clips,
        "deferred_stamp_clips": deferred_stamp_clips,
        "stamping_skipped_reason": stamping_skipped_reason,
        "api_calls_used": api_used,
        "unresolved_slugs": sorted(unresolved_slugs),
        "not_found": sorted(not_found_slugs),
        "existing": existing_out,
        "renamed": renamed_out,
        "missing": capped,
        "total_missing": len(missing_all),
        "truncated_by_limit": len(missing_all) > len(capped),
        "stamp_errors": stamp_errors,
    }
