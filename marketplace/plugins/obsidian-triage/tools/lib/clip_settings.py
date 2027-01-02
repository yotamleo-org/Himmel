"""Python side of lib/clip-settings.mjs: what the user switched off for clips in
this vault (<vault>/.clip-settings.json). The file and its rules are described
there."""
import functools
import json
import os
import pwd
import shutil
import subprocess
import sys
from pathlib import Path
from urllib.parse import urlsplit

SETTINGS_FILE = ".clip-settings.json"
NAMES = {
    "all": "clips",
    "browser": "clips from the browser",
    "telegram": "clips from Telegram",
    "x": "posts on X",
    "reddit": "Reddit",
    "repos": "GitHub",
}
OWN_FORM = "the note has your own form and stays as it is"
HOSTS = (
    ("x", ("x.com", "twitter.com")),
    ("reddit", ("reddit.com", "redd.it")),
    ("repos", ("github.com",)),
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
            return f"{NAMES[kind]} {'is' if kind in ('reddit', 'repos') else 'are'} switched off"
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


def _egress():
    """The egress part of config.json, {} without one. Raises when it cannot be read."""
    home = Path(__file__).resolve().parents[5] / "scripts" / "lib" / "policy-home.cjs"
    path = Path(pwd.getpwuid(os.getuid()).pw_dir) / ".himmel" / "config.json"
    if home.exists() and shutil.which("node"):
        path = Path(subprocess.run(["node", str(home), "path"], capture_output=True, text=True, check=True, timeout=20).stdout.strip())
    try:
        text = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        return {}
    return json.loads(text).get("egress") or {}


def firecrawl_base_url(env):
    """The Firecrawl server: egress.firecrawl_base_url, else FIRECRAWL_BASE_URL, else None
    (the hosted one). Raises ValueError when the setting cannot be read, so the key never
    goes to another server than the one that was set."""
    try:
        url = _egress().get("firecrawl_base_url")
    except (OSError, ValueError, AttributeError, subprocess.SubprocessError) as e:
        raise ValueError(f"config.json cannot be read ({type(e).__name__})") from e
    if url is None:
        return (env.get("FIRECRAWL_BASE_URL") or "").strip() or None
    if not isinstance(url, str) or not url.startswith("https://"):
        raise ValueError("egress.firecrawl_base_url in config.json must be an https address")
    return url


def own_firecrawl_server(env):
    """True when a server of your own is set, or that cannot be read: it never gets a key himmel keeps."""
    try:
        return firecrawl_base_url(env) is not None
    except ValueError:
        return True


@functools.cache
def x_api_chosen():
    """True when the user chose X's own interface (lib/x-api.mjs): then nothing
    asks FxTwitter. Also True when that cannot be read."""
    try:
        return "x_api_posts_per_month" in _egress()
    except (OSError, ValueError, AttributeError, subprocess.SubprocessError) as e:
        print(f"who reads posts on X cannot be read ({type(e).__name__}); FxTwitter is not asked", file=sys.stderr)
        return True


def repos_off(sources):
    return _first_off(sources, ("all", "repos"))
