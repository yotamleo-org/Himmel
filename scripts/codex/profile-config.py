#!/usr/bin/env python3
"""Read and update the Codex role-skills block without reserializing user settings."""

import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import stat
import sys
import tempfile
try:
    import tomllib
except ModuleNotFoundError:
    try:
        import tomli as tomllib
    except ModuleNotFoundError:
        print("codex-profiles: Python 3.11+ or the tomli module is required", file=sys.stderr)
        sys.exit(2)


START = b"# BEGIN HIMMEL CODEX ROLE SKILLS"
END = b"# END HIMMEL CODEX ROLE SKILLS"
BLOCK = re.compile(
    rb"\n" + START + rb" (present|missing) ([a-f0-9]{64})\n(.*?) " + END + rb"\n",
    re.DOTALL,
)


def snapshot(path):
    if path.is_symlink():
        raise ValueError(f"{path} is a symlink")
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return "", b"", 0o600
    with os.fdopen(fd, "rb") as file:
        info = os.fstat(file.fileno())
        if not stat.S_ISREG(info.st_mode):
            raise ValueError(f"{path} must be a regular file")
        data = file.read()
        mode = stat.S_IMODE(info.st_mode)
        stamp = f"{info.st_dev}:{info.st_ino}:{mode}:{info.st_mtime_ns}:{info.st_ctime_ns}:{digest(data)}"
        return stamp, data, mode


def digest(data):
    return hashlib.sha256(data).hexdigest()


def split_block(path, data):
    block = BLOCK.search(data)
    if data.count(START) == data.count(END) == 0:
        return data, b"", None
    if data.count(START) != 1 or data.count(END) != 1 or not block or (
        digest(block[3]).encode() != block[2]
    ):
        start = data.find(START)
        end = data.find(END)
        first = data.count(b"\n", 0, max(0, start)) + 1
        last = data.count(b"\n", 0, end if end >= start >= 0 else len(data)) + 1
        lines = data.splitlines()
        foreign = [
            str(index + 1) for index in range(first, last - 1)
            if not re.fullmatch(rb'\s*|\[\[skills\.config\]\]|(?:name|path) = ".*"|enabled = false', lines[index])
        ]
        detail = f"; unexpected lines {', '.join(foreign)}" if foreign else ""
        raise ValueError(
            f"{path}: managed block changed at lines {first}–{last}{detail}. "
            "Move foreign lines outside the block and restore the managed lines from a backup, then retry."
        )
    return data[:block.start()], data[block.end():], block


def make_block(origin, paths):
    body = "\n\n".join(
        f"[[skills.config]]\npath = {json.dumps(path, ensure_ascii=False)}\nenabled = false"
        for path in sorted(paths)
    ).encode()
    return b"\n" + START + b" " + origin + b" " + digest(body).encode() + b"\n" + body + b" " + END + b"\n"


def cleanup_file(path):
    try:
        path.unlink()
    except FileNotFoundError:
        pass
    except OSError as error:
        print(f"codex-profiles: warning: could not clean up {path}: {error}", file=sys.stderr)


def exchange_config(path, backup):
    import ctypes
    libc = ctypes.CDLL(None, use_errno=True)
    if sys.platform == "darwin" and hasattr(libc, "renamex_np"):
        result = libc.renamex_np(os.fsencode(path), os.fsencode(backup), 2)
    elif hasattr(libc, "renameat2"):
        result = libc.renameat2(-100, os.fsencode(path), -100, os.fsencode(backup), 2)
    else:
        raise OSError("atomic exchange of Codex config is not available")
    if result:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error), path)


def restore_edit(path, backup, staged, new, mode, delete):
    if delete:
        os.link(backup, path)
        return
    swap = backup.with_name(backup.name + ".restore")
    os.link(backup, swap)
    try:
        if not path.samefile(staged) or snapshot(path)[1:] != (new, mode):
            raise ValueError(f"{path} changed again")
        exchange_config(path, swap)
    except (OSError, ValueError):
        cleanup_file(swap)
        raise
    if not swap.samefile(staged) or snapshot(swap)[1:] != (new, mode):
        raise ValueError(f"another concurrent edit is preserved at {swap}")
    cleanup_file(swap)


def write_config(path, stamp, data, mode, new, delete):
    file = tempfile.NamedTemporaryFile(dir=path.parent, prefix=".config.toml.", delete=False)
    staged = Path(file.name)
    try:
        with file:
            os.fchmod(file.fileno(), mode)
            file.write(new)
            file.flush()
            os.fsync(file.fileno())
        require_current(path, stamp)
        if not stamp:
            os.link(staged, path)
            return
        now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ")
        backup = path.with_name(f"{path.name}.bak.pending-{now}")
        os.link(staged, backup)
        try:
            if delete:
                os.replace(path, backup)
            else:
                exchange_config(path, backup)
        except OSError:
            cleanup_file(backup)
            raise
        try:
            displaced, previous, previous_mode = snapshot(backup)
        except (OSError, ValueError):
            displaced = ""
            previous = previous_mode = None
        if previous != data or previous_mode != mode or displaced.split(":")[:4] != stamp.split(":")[:4]:
            message = f"{path} changed during publication. The displaced file is preserved at {backup}."
            if displaced:
                try:
                    restore_edit(path, backup, staged, new, mode, delete)
                except (OSError, ValueError) as error:
                    raise PublicationConflict(f"{message} Could not restore automatically: {error}") from error
                message += " The concurrent edit is live."
            raise PublicationConflict(message)
        try:
            os.link(backup, path.with_name(f"{path.name}.bak.{now}"))
            cleanup_file(backup)
        except OSError as error:
            print(f"codex-profiles: backup remains at {backup}: {error}", file=sys.stderr)
    finally:
        cleanup_file(staged)


class PublicationConflict(Exception):
    pass


def finish_publication(path, new, delete=False):
    try:
        backups = sorted(
            candidate for candidate in path.parent.glob("config.toml.bak.*")
            if re.fullmatch(r"config\.toml\.bak\.\d{8}T\d{6}\.\d{6}Z", candidate.name)
            and not candidate.is_symlink() and candidate.is_file()
        )
        for old in backups[:-5]:
            cleanup_file(old)
    except OSError as error:
        print(f"codex-profiles: warning: could not list backups of {path}: {error}", file=sys.stderr)
    message = f"{path} changed while publishing the role skills. Retry with the current file."
    try:
        current, actual, _ = snapshot(path)
    except (OSError, ValueError) as error:
        raise ValueError(message) from error
    if actual != new or bool(current) == delete:
        raise ValueError(message)
    return current


def publish_config(path, stamp, data, mode, new):
    if data == new:
        return stamp
    write_config(path, stamp, data, mode, new, False)
    return finish_publication(path, new)


def require_current(path, stamp):
    if snapshot(path)[0] != stamp:
        raise ValueError(f"{path} changed while preparing role skills. Retry with the current file.")


def reconcile(action, base, expected, staged, paths, changed):
    path = base / "config.toml"
    skills = base / "skills"
    owned = skills / "himmel-roles"
    for directory in (base, skills, owned):
        if directory.is_symlink() or (directory.exists() and not directory.is_dir()):
            raise ValueError(f"{directory} must be a real directory")
    stamp, data, mode = snapshot(path)
    if stamp != expected:
        raise ValueError(f"{path} changed while preparing role skills. Retry with the current file.")
    before, after, block = split_block(path, data)
    if block is None:
        if action == "remove" and not owned.exists():
            return
        if owned.exists() and (action != "apply" or changed):
            raise ValueError(f"{owned} has no managed config block. Move it away and run again.")
    origin = block[1] if block else (b"present" if stamp else b"missing")

    def render(disabled):
        result = before + make_block(origin, disabled) + after
        try:
            parsed = tomllib.loads(result.decode())
            entries = parsed["skills"]["config"] if disabled else []
        except (ValueError, KeyError, TypeError) as error:
            raise ValueError(f"{path}: can't add the role block to this skills configuration: {error}") from error
        if disabled and not paths_disabled(entries, disabled):
            raise ValueError(f"{path}: an existing skills.config entry names a managed role skill")
        return result

    if action == "remove":
        join = b"\n" if before and after and not before.endswith(b"\n") and not after.startswith(b"\n") else b""
        new = before + join + after
        try:
            tomllib.loads(new.decode())
        except ValueError as error:
            raise ValueError(f"{path}: can't remove the role block: {error}") from error
    elif action == "check-selected":
        render(paths)
        if block:
            entries = tomllib.loads(block[3].decode()).get("skills", {}).get("config", [])
            installed = {str(folder / "SKILL.md") for folder in owned.iterdir() if folder.is_dir()} if owned.exists() else set()
            if paths_disabled(entries, paths | installed) and not changed:
                return 0
        print("shared skill folder or config block differs")
        return 1
    else:
        new = render(paths)
    if action in ("check", "dry-run", "smoke"):
        if changed or data != new:
            print("shared skill folder or config block differs")
            return 1
        return 0

    protected = new
    if action == "apply" and owned.exists() and changed:
        old_paths = {
            str(folder / "SKILL.md") for folder in owned.iterdir()
            if not folder.is_symlink() and folder.is_dir()
        }
        protected = render(paths | old_paths)

    base.mkdir(parents=True, mode=0o700, exist_ok=True)
    lock = os.open(base, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX)
        require_current(path, stamp)
        if action == "apply" and not changed:
            publish_config(path, stamp, data, mode, new)
            return
        with tempfile.TemporaryDirectory(dir=base, prefix=".himmel-roles.") as pending:
            pending = Path(pending)
            if action == "apply":
                shutil.copytree(staged, pending / "new")
                stamp = publish_config(path, stamp, data, mode, protected)
                require_current(path, stamp)
                skills.mkdir(exist_ok=True)
            if owned.exists():
                owned.rename(pending / "old")
            if action == "apply":
                try:
                    (pending / "new").rename(owned)
                except OSError:
                    if (pending / "old").exists():
                        (pending / "old").rename(owned)
                    raise
                if protected != new:
                    publish_config(path, stamp, protected, mode, new)
                else:
                    require_current(path, stamp)
            else:
                delete = origin == b"missing" and not new
                try:
                    write_config(path, stamp, data, mode, new, delete)
                except PublicationConflict:
                    if (pending / "old").exists() and block[0] in snapshot(path)[1]:
                        (pending / "old").rename(owned)
                    raise
                except (OSError, ValueError):
                    if (pending / "old").exists():
                        (pending / "old").rename(owned)
                    raise
                finish_publication(path, new, delete)
    finally:
        os.close(lock)


def paths_disabled(entries, paths):
    for path in paths:
        states = [entry.get("enabled") for entry in entries if isinstance(entry, dict) and entry.get("path") == path]
        if len(states) != 1 or states[0] is not False:
            return False
    return True


def prompt_paths(lines, resolve=False):
    roots = {}
    for line in lines:
        line = line.rstrip("\n")
        alias = re.fullmatch(r"- `(r[0-9]+)` = `(/.+)`", line)
        if alias:
            roots[alias[1]] = alias[2]
        skill = re.fullmatch(r"- .* \(file: (.+)\)", line)
        if skill:
            file = skill[1]
            root, _, relative = file.partition("/")
            if root in roots:
                file = f"{roots[root]}/{relative}"
            if file.startswith("/"):
                print(os.path.realpath(file) if resolve else file)


def with_policy(generated, existing):
    keep = []
    args = iter(shlex.split(existing))
    for arg in args:
        flag, equals, value = arg.partition("=")
        if len(flag) > 2 and flag[:2] in ("-s", "-a", "-c", "-m"):
            flag, equals, value = arg[:2], True, arg[2:]
        if flag not in ("--sandbox", "-s", "--ask-for-approval", "-a", "--config", "-c", "--model", "-m"):
            continue
        if not equals:
            value = next(args, None)
            if value is None:
                raise ValueError(f"missing value for {flag}")
        if flag in ("--config", "-c"):
            key = value.partition("=")[0].strip()
            if key not in ("sandbox_mode", "approval_policy", "model"):
                continue
        else:
            key = "sandbox_mode" if flag in ("--sandbox", "-s") else flag
        if key == "sandbox_mode" and 'sandbox_mode="read-only"' in generated:
            continue
        keep.extend([arg] if equals else [flag, value])
    return " ".join([generated] + [shlex.quote(arg) for arg in keep]).strip()


def main():
    action, *args = sys.argv[1:]
    if action == "with-policy":
        print(with_policy(*args))
        return
    if action == "prompt-paths":
        return prompt_paths(sys.stdin, resolve=bool(args))
    if action == "split-args":
        for arg in shlex.split(args[0]):
            sys.stdout.buffer.write(os.fsencode(arg) + b"\0")
        return
    home, *args = args
    base = Path(home)
    if action == "plugin-enabled":
        path = base / "config.toml"
        stamp, data, _ = snapshot(path)
        if stamp != args[0]:
            raise ValueError(f"{path} changed while preparing role skills. Retry with the current file.")
        plugins = tomllib.loads(data.decode()).get("plugins", {})
        plugin = plugins.get("himmel-ops@himmel", {}) if isinstance(plugins, dict) else {}
        print("yes" if isinstance(plugin, dict) and plugin.get("enabled") is True else "no")
        return
    if action == "check-home":
        legacy = Path(args[0]).resolve()
        providers = (Path(args[1]) / "userdata/providers/codex").resolve()
        resolved = base.resolve()
        if legacy in (resolved, *resolved.parents) or providers in (resolved, *resolved.parents):
            raise ValueError(f"{base} is an old Codex profile home. Run this command from the plain Codex home.")
        return
    if base.is_symlink():
        raise ValueError(f"{base} must be a real directory")
    if action == "snapshot":
        stamp, data, _ = snapshot(base / "config.toml")
        print(f"{int(START in data)}:{stamp}")
        return
    expected, staged, path_file, changed = args
    paths = set(json.loads(Path(path_file).read_text()))
    return reconcile(action, base, expected, Path(staged), paths, changed == "yes")


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, PublicationConflict) as error:
        print(f"codex-profiles: {error}", file=sys.stderr)
        sys.exit(2)
