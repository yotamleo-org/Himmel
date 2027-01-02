import collections
import concurrent.futures
import contextlib
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import threading
import time

try:
    import fcntl
except ImportError:
    fcntl = None


HERE = Path(__file__).parent
SOURCE_DIRECTIVE = re.compile(rb"^[ \t]*#[ \t]*shellcheck[ \t]+(?:[^\n]*[ \t])?source=([^\s#]+)", re.M)
SOURCE_COMMAND = re.compile(rb"(?:^|[;&|()\s])(?:\.|source)[ \t]+(?:--[ \t]+)?([^\s;&|)#]+)", re.M)


def shellcheck_env():
    raw = os.environ.get("SHELLCHECK_OPTS")
    if not raw:
        return None
    kept = []
    skip = False
    for token in shlex.split(raw):
        if skip:
            skip = False
            continue
        if token.startswith("--"):
            head = token.split("=", 1)[0]
            if head.startswith("--f") and "--format".startswith(head):
                if "=" not in token:
                    skip = True
                continue
            kept.append(token)
            continue
        if token.startswith("-") and len(token) > 1:
            prefix = "-"
            idx = 1
            dropped = False
            while idx < len(token):
                ch = token[idx]
                if ch == "f":
                    if len(prefix) > 1:
                        kept.append(prefix)
                    if idx == len(token) - 1:
                        skip = True
                    dropped = True
                    break
                if ch in "ieoPsSW":
                    prefix += token[idx:]
                    break
                prefix += ch
                idx += 1
            if not dropped:
                kept.append(prefix)
            continue
        kept.append(token)
    env = os.environ.copy()
    if kept:
        env["SHELLCHECK_OPTS"] = shlex.join(kept)
    else:
        env.pop("SHELLCHECK_OPTS", None)
    return env


def source_graph(files, shellcheck_dir):
    known = set(files)
    by_real = {path.resolve(): path for path in files}
    base_dir = Path(shellcheck_dir) if shellcheck_dir else Path.cwd()
    deps = {path: [] for path in files}
    for origin in files:
        data = origin.read_bytes() if origin.is_file() else b""
        tokens = SOURCE_DIRECTIVE.findall(data) + SOURCE_COMMAND.findall(data)
        seen = set()
        for raw in tokens:
            token = os.fsdecode(raw).strip("\"'")
            if not token or token == "/dev/null":
                continue
            variants = [token]
            stripped = re.sub(r"^(?:\$\([^)]*\)|\$\{[^}]*\}|\$[A-Za-z_][A-Za-z0-9_]*)/", "", token)
            if stripped and stripped != token:
                variants.append(stripped)
            for item in variants:
                for anchor in (base_dir, origin.parent):
                    norm = Path(os.path.normpath(anchor / item))
                    target = norm if norm in known else by_real.get((anchor / item).resolve())
                    if target and target != origin and target not in seen:
                        seen.add(target)
                        deps[origin].append(target)
                        break
    return deps


def transitive_sources(targets, deps):
    target_set = set(targets)
    extra = []
    seen = set(targets)
    queue = collections.deque(targets)
    budget = 65536 - sum(len(os.fsencode(str(p))) + 1 for p in targets)
    while queue and budget > 0:
        current = queue.popleft()
        for nxt in deps.get(current, ()):
            if nxt not in seen:
                cost = len(os.fsencode(str(nxt))) + 1
                if cost > budget:
                    continue
                seen.add(nxt)
                budget -= cost
                if nxt not in target_set:
                    extra.append(nxt)
                queue.append(nxt)
    return extra


def batches_for(files, deps):
    if not deps:
        return [(files[i:i + 128], []) for i in range(0, len(files), 128)]
    order = {path: idx for idx, path in enumerate(files)}
    adj = {path: set(deps[path]) for path in files}
    for src, dsts in deps.items():
        for dst in dsts:
            adj[dst].add(src)
    visited = set()
    components = []
    for path in files:
        if path in visited:
            continue
        comp = []
        stack = [path]
        visited.add(path)
        while stack:
            cur = stack.pop()
            comp.append(cur)
            for nbr in adj[cur]:
                if nbr not in visited:
                    visited.add(nbr)
                    stack.append(nbr)
        comp.sort(key=order.__getitem__)
        components.append(comp)
    batches = []
    current = []
    current_bytes = 0
    for comp in components:
        if len(comp) > 128:
            if current:
                batches.append((current, transitive_sources(current, deps)))
                current, current_bytes = [], 0
            for start in range(0, len(comp), 128):
                chunk = comp[start:start + 128]
                batches.append((chunk, transitive_sources(chunk, deps)))
            continue
        comp_bytes = sum(len(os.fsencode(str(p))) + 1 for p in comp)
        if current and (len(current) + len(comp) > 128 or current_bytes + comp_bytes > 65536):
            batches.append((current, transitive_sources(current, deps)))
            current, current_bytes = [], 0
        current.extend(comp)
        current_bytes += comp_bytes
    if current:
        batches.append((current, transitive_sources(current, deps)))
    return batches


def is_shell(path):
    with path.open("rb") as source:
        return path.suffix in (".sh", ".bash") or bool(re.match(rb"^#![^\n]*sh", source.readline(8192)))


def dependents(root, changed):
    names = subprocess.check_output(["git", "diff", "-z", "--name-only", "--no-renames", changed, "--"], cwd=root)
    seeds = [Path(root) / os.fsdecode(name) for name in names.split(b"\0") if name]
    command = ["git", "grep", "-lzIE", r"(^|[^[:alnum:]_])(\.|source)[[:space:]]|shellcheck[[:space:]].*source=", "--", ":!scripts/statusline/"]
    names = subprocess.run(command, cwd=root, stdout=subprocess.PIPE)
    if names.returncode not in (0, 1):
        raise RuntimeError(f"git grep exited {names.returncode}")
    origins = [Path(root) / os.fsdecode(name) for name in names.stdout.split(b"\0") if name]
    origins = [path for path in origins if path.is_file()]
    readers = collections.defaultdict(set)
    for origin, sources in source_graph(list(dict.fromkeys([*seeds, *origins])), root).items():
        for source in sources:
            readers[source].add(origin)
    found = set(seeds)
    queue = list(seeds)
    while queue:
        new = readers[queue.pop()] - found
        found |= new
        queue.extend(new)
    return sorted(path for path in found - set(seeds) if is_shell(path))


def parse_file(path):
    with path.open("rb") as stream:
        needs_quote_check = re.search(rb"\b(?:awk|sed|perl)(?:\s|$)", stream.read())
    command = ["bash", HERE / "hook-parse-check.sh", path] if needs_quote_check else ["bash", "-n", path]
    result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if result.returncode == 0:
        return []
    message = os.fsdecode(result.stdout).strip()
    if needs_quote_check and result.returncode == 1:
        matches = re.findall(r"^  \[(parse|quote-break)\] (.*)$", os.fsdecode(result.stdout), re.M)
        if matches:
            return matches
    return [("parse", message or "shell syntax check failed")]


def processors():
    return len(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else os.cpu_count() or 1


def take_place():
    """One ShellCheck can hold 1 GB, and runs of several agents meet on one computer: all runs share one place for each 4 GB of memory, at most one for each processor. A lock ends with its process."""
    try:
        folder = Path.home() / ".himmel" / "locks"
        folder.mkdir(parents=True, exist_ok=True)
        count = max(1, min(processors(), os.sysconf("SC_PHYS_PAGES") * os.sysconf("SC_PAGE_SIZE") // 2**32))
        while True:
            for n in range(count):
                lock = (folder / f"shellcheck-{n}").open("a")
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    return lock
                except BlockingIOError:
                    lock.close()
            if not told.is_set():
                told.set()
                print("shell-lint: all places for ShellCheck on this computer are in use; waiting", file=sys.stderr)
            time.sleep(0.2)
    except (OSError, RuntimeError):
        return None


told = threading.Event()


@contextlib.contextmanager
def place():
    lock = take_place() if fcntl and not os.environ.get("CI") else None
    try:
        yield
    finally:
        if lock:
            lock.close()


def shellcheck_findings(files, extra_sources, shellcheck_dir, sc_env, follow):
    sc_files = [*files, *extra_sources]
    with place():
        result = subprocess.run(["shellcheck", *(["--external-sources"] if follow else []), "--format=json", "--", *sc_files],
                                cwd=shellcheck_dir, env=sc_env, stdout=subprocess.PIPE)
    if not result.returncode:
        return {}
    if result.returncode != 1:
        raise RuntimeError(f"shellcheck exited {result.returncode}")
    diagnostics = collections.defaultdict(list)
    for row in json.loads(result.stdout):
        diagnostics[Path(row["file"])].append(f'line {row["line"]}: SC{row["code"]} {row["message"]}')
    if not diagnostics or set(diagnostics) - set(sc_files):
        raise RuntimeError("unattributed shellcheck failure")
    return {path: [("shellcheck", "\n    ".join(diagnostics[path]))] for path in files if path in diagnostics}


def scan(batch, extra_sources, shellcheck, shellcheck_dir, sc_env, follow, parse_workers):
    findings = collections.defaultdict(list)
    files = list(batch)
    result = subprocess.check_output(["awk", "-f", HERE / "shell-lint-batch.awk", *files],
                                     env={**os.environ, "LC_ALL": "C"})
    for row in os.fsdecode(result).split("\n"):
        if row:
            index, tag, number, line = row.split("\t", 3)
            findings[files[int(index)]].append((tag, f"line {number}: {line}"))
    with concurrent.futures.ThreadPoolExecutor(max_workers=parse_workers) as pool:
        for path, issues in zip(files, pool.map(parse_file, files)):
            findings[path].extend(issues)
    if shellcheck:
        for path, issues in shellcheck_findings(files, extra_sources, shellcheck_dir, sc_env, follow).items():
            findings[path].extend(issues)
    return findings


def lines(fd):
    return [os.fsdecode(s) for s in fd.read().split(b"\n") if s]


def snapshot(root, destination, names, shell_only=False):
    cmd = [sys.executable, HERE.parent / "lib" / "staged-index-files.py"]
    if shell_only:
        cmd.append("--shell-only")
    cmd.append(destination)
    subprocess.run(cmd, input=names, cwd=root, check=True)


def shellcheck_reads_sources(scratch, configs):
    if os.environ.get("SHELLCHECK_OPTS"):
        return True
    home = Path.home()
    candidates = [scratch / os.fsdecode(name) for name in configs]
    candidates.extend([home / ".shellcheckrc",
                       Path(os.environ.get("XDG_CONFIG_HOME") or home / ".config") / "shellcheckrc"])
    enabled = re.compile(rb"""^[ \t]*external-sources[ \t]*=[ \t]*["']?true["']?(?:[ \t#\r]|$)""", re.M | re.I)
    return any(rc.is_file() and enabled.search(rc.read_bytes()) for rc in candidates)


def reusable_files(root, files):
    if not files or Path.cwd() != Path(root):
        return set()
    try:
        from pre_commit.clientlib import load_config
        from pre_commit.commands.run import Classifier
        from pre_commit.repository import all_hooks
        from pre_commit.store import Store

        changed = subprocess.check_output(["git", "diff", "--name-only", "--no-renames", "-z", "HEAD^1...HEAD^2"])
        selected = set(os.fsdecode(p) for p in changed.split(b"\0") if p)
        if ".pre-commit-config.yaml" in selected or os.environ.get("SKIP"):
            return set()
        config = load_config(".pre-commit-config.yaml")
        hook, = (h for h in all_hooks(config, Store()) if h.id == "shellcheck")
        if not hook.pass_filenames or hook.entry != "shellcheck" or hook.args or "manual" not in hook.stages:
            return set()
        names = [str(path.relative_to(root)) for path in files]
        classifier = Classifier.from_config((name for name in names if name in selected), config["files"], config["exclude"])
        return {Path(root) / name for name in classifier.filenames_for_hook(hook)}
    except Exception as error:
        print(f"shell-lint: cannot reuse ShellCheck verdict: {error}", file=sys.stderr)
        return set()


def scan_batches(batches, shellcheck, covered, sc_dir, sc_env, follow, readers):
    try:
        cpus = max(1, int(subprocess.check_output(["nproc"], stderr=subprocess.DEVNULL)))
    except (OSError, ValueError, subprocess.SubprocessError):
        cpus = processors()
    sc_workers = min(cpus, int(os.environ.get("SHELL_LINT_JOBS") or (2 if os.environ.get("CI") else 1))) if follow else cpus
    workers = max(1, min(sc_workers, len(batches)))
    parse_workers = max(1, min(4, cpus // workers))
    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as pool:
        yield from pool.map(lambda batch: scan(*batch, shellcheck and not covered.issuperset(batch[0]), sc_dir, sc_env, follow, parse_workers), batches)
    with concurrent.futures.ThreadPoolExecutor(max_workers=sc_workers) as pool:
        yield from pool.map(lambda start: shellcheck_findings(readers[start:start + 4], [], sc_dir, sc_env, follow), range(0, len(readers), 4))


def lint(scratch):
    root, baseline, write, shellcheck, explicit, with_sources = sys.argv[1:]
    limits = {}
    with os.fdopen(3, "rb") as source:
        for row in lines(source):
            fields = row.split("\t")
            if len(fields) >= 3:
                limits[tuple(fields[:2])] = int(fields[2])
    paths = {Path(p).absolute(): p for p in lines(sys.stdin.buffer)}
    with os.fdopen(4, "rb") as source:
        staged = lines(source)
    if staged:
        names = b"".join(os.fsencode(p) + b"\0" for p in staged)
        configs = []
        if shellcheck == "1":
            tracked = subprocess.check_output(["git", "ls-files", "-z"], cwd=root)
            configs = [p for p in tracked.split(b"\0") if os.path.basename(p) in (b".shellcheckrc", b"shellcheckrc")]
            names += b"".join(p + b"\0" for p in configs)
        snapshot(root, scratch, names, shell_only=True)
        if shellcheck == "1" and shellcheck_reads_sources(scratch, configs):
            snapshot(root, scratch, tracked)
        for rel in staged:
            path = scratch / rel
            if path.is_file():
                paths[path] = str(Path(root) / rel)
    checked = missing = failures = 0
    shell_files = {}
    rows = []
    for path, name in paths.items():
        if "scripts/statusline/" in name:
            continue
        if not path.is_file():
            print(f"shell-lint: skipping missing file: {name}", file=sys.stderr)
            missing += 1
            continue
        shell = is_shell(path)
        if shell:
            shell_files[path] = name
        if shell or scratch not in path.parents:
            checked += 1
    files = list(shell_files)
    follow = bool(with_sources) and shellcheck == "1"
    sc_dir = scratch if staged else root if follow else None
    covered = reusable_files(root, files) if shellcheck == "2" else set()
    needs_sc = follow or shellcheck != "0" and not covered.issuperset(files)
    sc_env = shellcheck_env() if needs_sc else None
    readers = dependents(root, with_sources) if follow else []
    shell_files.update((path, str(path)) for path in readers)
    deps = source_graph(files, sc_dir) if needs_sc and not follow and len(files) > 128 else None
    batches = [(files[i:i + 4], []) for i in range(0, len(files), 4)] if follow else batches_for(files, deps)
    for issues in scan_batches(batches, needs_sc, covered, sc_dir, sc_env, follow, readers):
        for path, findings in issues.items():
            name = shell_files[path]
            key = name
            if root and name.startswith(root + os.sep):
                key = name[len(root) + 1:]
            if key.startswith("./"):
                key = key[2:]
            counts = collections.Counter(tag for tag, _ in findings)
            rows.extend(f"{key}\t{tag}\t{n}\n" for tag, n in counts.items() if tag != "parse")
            report = [(tag, msg) for tag, msg in findings if tag == "parse" or
                      (write != "1" and counts[tag] > (0 if path in readers else limits.get((key, tag), 0)))]
            if report:
                failures += 1
                print(f"{name}:")
                for tag, msg in report:
                    print(f"  [{tag}] {msg}")
    if explicit == "1" and not checked and missing:
        print("shell-lint: none of the named files exist", file=sys.stderr)
        return 2
    if write == "1":
        Path(baseline).write_bytes(os.fsencode("".join(sorted(rows))))
        print(f"shell-lint: wrote {len(rows)} baseline row(s) to {baseline}")
    if readers:
        print(f"shell-lint: ShellCheck also read {len(readers)} file(s) that source a changed one")
    if failures:
        print(f"shell-lint: {failures} file(s) with issues")
        return 1
    print(f"shell-lint: clean ({checked} file(s) checked)")
    return 0


if __name__ == "__main__":
    try:
        with tempfile.TemporaryDirectory() as directory:
            sys.exit(lint(Path(directory)))
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        print(f"shell-lint: {error}", file=sys.stderr)
        sys.exit(2)
