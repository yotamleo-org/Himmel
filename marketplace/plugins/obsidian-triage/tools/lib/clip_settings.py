"""Python side of lib/clip-settings.mjs: what the user switched off for clips in
this vault (<vault>/.clip-settings.json). The file and its rules are described
there."""
import json
from pathlib import Path
from urllib.parse import urlsplit

SETTINGS_FILE = ".clip-settings.json"
NAMES = {
    "all": "clips",
    "browser": "clips from the browser",
    "telegram": "clips from Telegram",
    "x": "posts on X",
    "reddit": "Reddit",
    "repos": "GitHub and Bitbucket",
}
OWN_FORM = "the note has your own form and stays as it is"
HOSTS = (
    ("x", ("x.com", "twitter.com")),
    ("reddit", ("reddit.com", "redd.it")),
    ("repos", ("github.com", "bitbucket.org")),
)


def load_sources(vault):
    try:
        doc = json.loads((Path(vault) / SETTINGS_FILE).read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}
    except OSError as e:
        raise ValueError(f"{SETTINGS_FILE} cannot be read ({type(e).__name__})") from e
    except ValueError as e:
        raise ValueError(f"{SETTINGS_FILE} is not valid JSON") from e
    sources = doc.get("sources", {}) if isinstance(doc, dict) else None
    if not isinstance(sources, dict):
        raise ValueError(f'{SETTINGS_FILE}: "sources" must hold names with true or false')
    for key, value in sources.items():
        if key not in NAMES:
            raise ValueError(f'{SETTINGS_FILE}: unknown source "{key}" (known: {", ".join(NAMES)})')
        if not isinstance(value, bool):
            raise ValueError(f'{SETTINGS_FILE}: "{key}" must be true or false')
    return sources


def _site_of(source):
    try:
        host = (urlsplit(str(source or "").strip().strip("\"'")).hostname or "").rstrip(".")
    except ValueError:
        return None
    for kind, names in HOSTS:
        if any(host == n or host.endswith(f".{n}") for n in names):
            return kind
    return None


def _first_off(sources, kinds):
    for kind in kinds:
        if kind and sources.get(kind) is False:
            return f"{NAMES[kind]} {'is' if kind == 'reddit' else 'are'} switched off"
    return None


def off_reason(sources, fm):
    """The words for what is switched off for this note, or None. A note without
    clipped_via came from the browser. A note in the user's own form is finished:
    nothing is added to it."""
    if fm.get("clip_form") == "own":
        return OWN_FORM
    via = str(fm.get("clipped_via") or "").strip().strip("\"'")
    origin = ("telegram" if via == "telegram" else None) if via else "browser"
    return _first_off(sources, ("all", origin, _site_of(fm.get("source"))))


def repos_off(sources):
    return _first_off(sources, ("all", "repos"))
