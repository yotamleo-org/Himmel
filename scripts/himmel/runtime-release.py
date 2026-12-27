"""Build the hook payload, or validate it in a private directory before publication."""

import hashlib
import json
import re
import shutil
import stat
import subprocess
import sys
import tarfile
from pathlib import Path

REGISTRY = "scripts/guardrails/guards.json"
INDEX = "registry/guards.index.json"
MANIFEST = "manifest.json"


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def write_json(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, sort_keys=True) + "\n", encoding="utf-8")


def hook_index(registry):
    groups = []
    for group in registry["groups"]:
        table, key = group["table"], group["id"]
        if table != group["harness"]:
            continue
        members = [
            {"guard": g["id"], "script": "scripts/hooks/" + g["script"], "order": g["order"][key]}
            for g in registry["guards"]
            if key in g["group"].get(table, []) and re.fullmatch(r"[\w.-]+\.sh", g["script"])
        ]
        if members:
            groups.append({"id": key, "event": group["event"], "matcher": group["matcher"] or "*",
                           "harnesses": [table], "members": sorted(members, key=lambda m: m["order"])})
    return {"format": 1, "groups": groups}


def check_layout(stage, files):
    required = {"himmel", REGISTRY, INDEX, "scripts/harnesses/claude.json"}
    if not required.issubset(files):
        raise ValueError("incomplete runtime")
    index = json.loads((stage / INDEX).read_bytes())
    if index["format"] != 1 or not index["groups"]:
        raise ValueError("missing guard groups")
    for group in index["groups"]:
        if not group["members"]:
            raise ValueError("empty guard group")
        for member in group["members"]:
            path = member["script"]
            if not path.startswith("scripts/hooks/") or path not in files:
                raise ValueError(f"missing check {path}")


def pack(stage):
    roots = ["scripts/" + name for name in (
        "hooks", "lib", "guardrails", "harnesses", "himmelctl/lib", "himmel", "handover",
        "lanes/lib", "chokepoints.json", "context-fill.sh", "qmd/vocab-expand.py")]
    roots += ["marketplace/plugins/himmel-ops/hooks", "marketplace/plugins/himmel-bus/lib"]
    paths = subprocess.check_output(["git", "ls-files", "-z", "--", *roots]).decode().split("\0")
    for name in paths:
        path = Path(name)
        if name != "scripts/lib/test-run-guard":
            if path.name.startswith("test-") or "fixtures" in path.parts or "testdata" in path.parts:
                continue
            if path.suffix not in {".sh", ".py", ".js", ".cjs", ".mjs", ".jq", ".json", ".tsv"}:
                continue
        if path.is_symlink() or not path.is_file():
            raise ValueError(f"not a regular release file: {name}")
        (stage / name).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(path, stage / name)
    write_json(stage / INDEX, hook_index(json.loads((stage / REGISTRY).read_bytes())))
    files = {str(f.relative_to(stage)): digest(f) for f in stage.rglob("*") if f.is_file()}
    check_layout(stage, files)
    write_json(stage / MANIFEST, {"files": files})


def unpack(stage, archive, name, binary, manifest, home):
    files = {}
    with tarfile.open(archive, "r:gz") as tgz:
        for entry in tgz:
            if entry.isdir():
                continue
            prefix, sep, rel = entry.name.partition("/")
            path = Path(rel)
            if (not entry.isreg() or prefix != name or not sep or path.is_absolute()
                    or str(path) != rel or ".." in path.parts or rel in files):
                raise ValueError(f"unsafe or duplicate member: {entry.name}")
            target = stage / path
            target.parent.mkdir(parents=True, exist_ok=True)
            with tgz.extractfile(entry) as src, target.open("xb") as dst:
                shutil.copyfileobj(src, dst)
            target.chmod(0o755 if rel == "himmel" or entry.mode & 0o111 else 0o644)
            files[rel] = digest(target)
    if files.pop(MANIFEST, None) != manifest or files.get("himmel") != binary:
        raise ValueError("release does not match the pointer")
    if json.loads((stage / MANIFEST).read_bytes())["files"] != files:
        raise ValueError("release does not match its manifest")
    check_layout(stage, files)

    aliases = {}
    projects = Path(home).parent / "projects"
    for policy in projects.glob("*/policy.json"):
        project = policy.parent.name
        if not re.fullmatch(r"[A-Za-z0-9-]{1,64}", project):
            continue
        external = policy.parent / "index.json"
        if external.is_symlink() or not external.is_file() or digest(external) != files[INDEX]:
            raise ValueError(f"project {project} needs the release index")
        aliases[f"projects/{project}/index.json"] = files[INDEX]
    if aliases:
        write_json(stage / MANIFEST, {"files": {**files, **aliases}})
    key = digest(stage / MANIFEST)
    dest = Path(home) / "store" / key
    if dest.is_symlink():
        raise ValueError("linked store entry")
    if dest.exists():
        files[MANIFEST] = key
        for rel, expected in files.items():
            path = dest / rel
            if rel == "himmel" and path.is_symlink():
                continue
            if path.resolve() != path or not stat.S_ISREG(path.lstat().st_mode) or digest(path) != expected:
                raise ValueError(f"damaged stored file: {rel}")
        if (dest / "himmel").is_symlink():
            (stage / "himmel").replace(dest / "himmel")
        elif not (dest / "himmel").stat().st_mode & 0o100:
            raise ValueError("stored program is not executable")
    else:
        stage.rename(dest)
    print(key)


if __name__ == "__main__":
    try:
        if sys.argv[1] == "pack":
            pack(Path(sys.argv[2]))
        else:
            unpack(Path(sys.argv[2]), *sys.argv[3:])
    except (OSError, ValueError, KeyError, TypeError, tarfile.TarError) as error:
        sys.exit(f"runtime release: {error}")
